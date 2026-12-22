# Jos to check the status of pipeline runs
require 'English'
require 'thread/pool'
require 'json'
require './lib/instrument'
require './lib/cloudwatch_util'

# Benchmark status will not be updated faster than this.
IDSEQ_BENCH_UPDATE_FREQUENCY_SECONDS = 600

# A benchmark sample will not be resubmitted faster than this.
IDSEQ_BENCH_MIN_FREQUENCY_HOURS = 1.0

# This is under version control at idseq-web/config/idseq-bench-config.json, and deployed
# by copying to the S3 location below.
IDSEQ_BENCH_BUCKET = "idseq-bench".freeze
IDSEQ_BENCH_KEY_CONFIG = "config.v2.json".freeze

AWS_DEFAULT_REGION = ENV.fetch('AWS_DEFAULT_REGION') { "us-west-2" }

class CheckPipelineRuns
  # Concurrency allowed
  MAX_SHARDS = 10
  MIN_JOBS_PER_SHARD = 20

  @sleep_quantum = 5.0

  @shutdown_requested = false

  class << self
    attr_accessor :shutdown_requested
  end

  def self.update_jobs(num_shards, shard_id, pr_ids)
    ActiveRecord::Base.connection.reconnect! if shard_id > 0
    num_pr = pr_ids.count
    Rails.logger.info("New pipeline monitor loop started with #{num_pr} pr. shard #{shard_id} out of #{num_shards}")
    pr_ids.each do |prid|
      next unless prid % num_shards == shard_id

      pr = PipelineRun.find_by(id: prid)
      next unless pr

      begin
        break if @shutdown_requested

        Rails.logger.info("  Checking pipeline run #{pr.id} for sample #{pr.sample_id}")

        if AppConfigHelper.get_app_config(AppConfig::ENABLE_SFN_NOTIFICATIONS) != "1"
          # Branch by technology exactly as HandleSfnNotifications does: long-read (nanopore) is a
          # SINGLE-STAGE SFN run, so it must poll via update_single_stage_run_status; the multi-
          # stage update_job_status (active_stage/DAG) is for illumina short-read only. Without
          # this, a polling sandbox leaves nanopore runs stuck on RUNNING.
          if pr.technology == PipelineRun::TECHNOLOGY_INPUT[:nanopore]
            pr.update_single_stage_run_status
          else
            pr.update_job_status
          end
        end
      rescue StandardError => exception
        LogUtil.log_error(
          "Updating pipeline run #{pr.id} failed with exception: #{exception.message}",
          exception: exception,
          pipeline_run_id: pr.id
        )
      end
    end
  end

  # Poll WorkflowRun status (consensus-genome, amr, benchmark) the way update_jobs polls the
  # mNGS PipelineRuns. WorkflowRuns are normally driven by SFN notifications
  # (HandleSfnNotifications), so in a NOTIFICATION deployment (dev/staging/prod, which run
  # shoryuken) this method is a no-op guard. But a POLLING deployment -- a preview sandbox, which
  # sets ENABLE_SFN_NOTIFICATIONS != "1" and runs NO shoryuken (a sandbox shoryuken would steal
  # dev's shared notification-queue messages) -- has no notifier, so without this a WorkflowRun's
  # status never leaves RUNNING even though the SFN execution finished. update_status with no
  # argument self-fetches the SFN execution status (and, on SUCCEEDED, finalizes + loads cached
  # results), exactly as the notification handler would. Counts are tiny in a sandbox, so no
  # sharding/forking is needed here.
  def self.update_workflow_run_jobs
    return if AppConfigHelper.get_app_config(AppConfig::ENABLE_SFN_NOTIFICATIONS) == "1"

    WorkflowRun.in_progress.pluck(:id).each do |wrid|
      break if @shutdown_requested

      wr = WorkflowRun.find_by(id: wrid)
      next unless wr

      begin
        Rails.logger.info("  Checking workflow run #{wr.id} for sample #{wr.sample_id}")
        wr.update_status
      rescue StandardError => exception
        LogUtil.log_error(
          "Updating workflow run #{wr.id} failed with exception: #{exception.message}",
          exception: exception,
          workflow_run_id: wr.id
        )
      end
    end
  end

  def self.benchmark_sample_name(s3_path, timestamp_str, metadata_prefix)
    # Benchmark sample names start with a prefix determined uniquely from the s3 path,
    # like so: "idseq-bench-1|".  This enables finding quickly all samples submitted for
    # a given benchmark.  That text is followed by a unix timestamp of the creation time,
    # only because within a project, sample names must be unique.  Finally, a long metadata_prefix
    # describes the benchmark contents.  The whole thing looks like
    # "idseq-bench-1|1539204106|norg_1|nacc_1|uniform_weight_per_organism|hiseq_reads|viruses|chikungunya|37124|v4"
    items = s3_path.split("/")
    result = items[-2] + "-" + items[-1] + "|"
    return result if timestamp_str.blank?

    result = result + timestamp_str + "|"
    return result if metadata_prefix.blank?

    result + metadata_prefix.gsub("__", "|") # vertical bars are prettier
  end

  def self.benchmark_sample_name_prefix(s3_path)
    benchmark_sample_name(s3_path, "", "")
  end

  def self.benchmark_has_git_commit(metadata)
    return metadata['idseq_bench_reproducible'] && metadata['idseq_bench_git_hash'].length == 40
  end

  def self.benchmark_has_configuration(metadata, s3_bucket, s3_key)
    if metadata['iss_version'] && metadata['idseq_bench_version'] && metadata['prefix']
      response = S3_CLIENT.get_object(bucket: s3_bucket, key: "#{s3_key}/#{metadata['prefix']}.yaml")
      return response.content_length > 0
    end
    return false
  end

  def self.create_sample_for_benchmark(s3_bucket, s3_key, pipeline_commit, web_commit, bm_pipeline_branch, bm_user, bm_project, bm_host, bm_comment, t_now)
    # metadata.json is produced by idseq-bench
    s3_path = "s3://#{s3_bucket}/#{s3_key}"
    metadata_s3_path = "#{s3_path}/metadata.json"
    raw_metadata = S3Util.get_s3_file(metadata_s3_path, level: :warn)
    metadata = parse_json_or_nil(raw_metadata, "benchmark metadata #{metadata_s3_path}")
    if metadata.nil? || metadata['fastqs'].nil?
      raise "Refusing to create benchmark sample: missing or unparseable json at #{metadata_s3_path}"
    end

    input_files_attributes = metadata['fastqs'].map do |fq|
      {
        name: fq,
        source: s3_path + "/" + fq,
        source_type: InputFile::SOURCE_TYPE_S3,
        upload_client: InputFile::UPLOAD_CLIENT_INTERNAL,
        file_type: InputFile::FILE_TYPE_FASTQ,
      }
    end

    # Keep support for older benchmarks (reproducible throught git commit) while
    # checking for new reproducible conditions (configuration file in s3 and package versions)
    unless benchmark_has_git_commit(metadata) || benchmark_has_configuration(metadata, s3_bucket, s3_key)
      raise "Refusing to create sample for irreproducible benchmark #{s3_path}. Include git commit or configuration file named '#{metadata['prefix']}.yaml'."
    end

    Rails.logger.info("Creating benchmark sample from #{s3_path} with #{metadata['verified_total_reads']} reads.")
    bm_sample_name = benchmark_sample_name(s3_path, t_now.floor.to_s, metadata['prefix'])
    # Add benchmark comment to existing metadata, and dump metadata json into sample_notes.
    # Tags added here are capitalized.  If a COMMENT tag already exists in metadata, prepend to it.
    existing_comment = metadata['COMMENT']
    comment_separator = "\n"
    comment_separator = "" if existing_comment.blank?
    comment_separator = "" if bm_comment.blank?
    new_metadata = {}
    # HACK: We want COMMENT and ORIGIN to appear at the top in the json dump, and this trick does it.
    new_metadata['COMMENT'] = (bm_comment || "") + comment_separator + (existing_comment || "")
    new_metadata['ORIGIN'] = s3_path
    metadata.each do |k, v|
      next if k == "COMMENT"
      next if k == "ORIGIN"

      new_metadata[k] = v
    end
    bm_sample_params = {
      name: bm_sample_name,
      host_genome_id: bm_host.id,
      project_id: bm_project.id,
      user_id: bm_user.id,
      input_files_attributes: input_files_attributes,
      web_commit: web_commit,
      pipeline_commit: pipeline_commit,
      pipeline_branch: bm_pipeline_branch,
      sample_notes: JSON.pretty_generate(new_metadata),
    }
    @bm_sample = Sample.new(bm_sample_params)
    # HACK: Not really sure why we have to manually set the status to STATUS_CREATED here,
    # but if we don't, the sample is never picked up by the uploader.
    @bm_sample.status ||= Sample::STATUS_CREATED
    unless @bm_sample.save
      raise "Error creating benchmark sample with #{JSON.pretty_generate(bm_sample_params)}."
    end

    Rails.logger.info("Benchmark sample #{@bm_sample.id} created successfully.")
  end

  def self.prop_get(dict, property, defaults)
    return dict[property] if dict.key?(property)

    defaults[property]
  end

  # Parse JSON that originates from an external command (e.g. `aws s3 cp ... -`).
  # If the command fails, the object is missing, or credentials/network hiccup,
  # the body comes back blank and `JSON.parse('')` raises
  # `JSON::ParserError: 859: unexpected token at ''`. This was the single highest-
  # volume Sentry error for the pipeline monitor (Forgejo #388). Treat a blank or
  # unparseable body as "no config available" and let the caller skip gracefully.
  def self.parse_json_or_nil(raw, context)
    if raw.blank?
      Rails.logger.warn("Skipping JSON parse for #{context}: empty/blank body.")
      return nil
    end
    JSON.parse(raw)
  rescue JSON::ParserError => exception
    LogUtil.log_error(
      "Failed to parse JSON for #{context}: #{exception.message}",
      exception: exception
    )
    nil
  end

  def self.benchmark_update(t_now)
    Rails.logger.info("Benchmark update.")
    config = parse_json_or_nil(S3Util.get_s3_file("s3://#{IDSEQ_BENCH_BUCKET}/#{IDSEQ_BENCH_KEY_CONFIG}", level: :warn), "benchmark config")
    unless config && config['active_benchmarks']
      Rails.logger.info("Benchmark config unavailable or empty; skipping benchmark update.")
      return
    end
    defaults = config['defaults']
    web_commit = ENV['GIT_VERSION'] || ""
    config['active_benchmarks'].each do |bm_props|
      s3_bucket = prop_get(bm_props, 'bucket', defaults)
      s3_key = prop_get(bm_props, 'key', defaults)
      s3_path = "s3://#{s3_bucket}/#{s3_key}"
      bm_environments = prop_get(bm_props, 'environments', defaults)
      unless bm_environments.include?(Rails.env)
        Rails.logger.info("Benchmark not enabled for #{Rails.env} environment: #{s3_path}")
        next
      end
      bm_project_name = prop_get(bm_props, 'project_name', defaults)
      bm_proj = Project.find_by(name: bm_project_name)
      unless bm_proj
        Rails.logger.info("Benchmark requires non-existent project #{bm_project_name}: #{s3_path}")
        next
      end
      bm_frequency_hours = prop_get(bm_props, 'frequency_hours', defaults)
      bm_frequency_seconds = bm_frequency_hours * 3600
      unless bm_frequency_hours >= IDSEQ_BENCH_MIN_FREQUENCY_HOURS
        Rails.logger.info("Benchmark frequency under #{IDSEQ_BENCH_MIN_FREQUENCY_HOURS} hour: #{s3_path}")
        next
      end
      bm_name_prefix = benchmark_sample_name_prefix(s3_path)
      sql_query = "
        SELECT
          id,
          project_id,
          EXTRACT(EPOCH FROM created_at) as unixtime_of_creation
        FROM samples
        WHERE
              project_id = #{bm_proj.id}
          AND created_at > to_timestamp(#{t_now - bm_frequency_seconds})
          AND name LIKE '#{bm_name_prefix}%'
      "
      bm_pipeline_branch = prop_get(bm_props, "pipeline_branch", defaults)
      pipeline_commit = Sample.pipeline_commit(bm_pipeline_branch) || ""
      commit_filter = ""
      if pipeline_commit.present? && prop_get(bm_props, "trigger_on_pipeline_change", defaults)
        sql_query += "    AND pipeline_commit = \"#{pipeline_commit}\""
        commit_filter += "on " + pipeline_commit
      end
      if web_commit.present? && prop_get(bm_props, "trigger_on_webapp_change", defaults)
        sql_query += "    AND web_commit = \"#{web_commit}\""
        commit_filter += "-" + web_commit
      end
      sql_results = Sample.connection.select_all(sql_query).to_a
      unless sql_results.empty?
        most_recent_submission = sql_results.pluck('unixtime_of_creation').max
        hours_since_last_run = Integer((t_now - most_recent_submission) / 360) / 10.0
        Rails.logger.info("Benchmark last ran #{hours_since_last_run} hours ago #{commit_filter}: #{s3_path}")
        next
      end
      Rails.logger.info("Submitting benchmark: #{s3_path}")
      bm_user_email = prop_get(bm_props, 'user_email', defaults)
      bm_user = User.find_by(email: bm_user_email)
      bm_host_name = prop_get(bm_props, 'host', defaults)
      bm_host = HostGenome.find_by(name: bm_host_name)
      bm_comment = prop_get(bm_props, 'comment', defaults)
      begin
        create_sample_for_benchmark(s3_bucket, s3_key, pipeline_commit, web_commit, bm_pipeline_branch, bm_user, bm_proj, bm_host, bm_comment, t_now)
      rescue StandardError => exception
        LogUtil.log_error(
          "Creating sample for benchmark #{s3_path} failed with exception: #{exception.message}",
          exception: exception,
          s3_path: s3_path
        )
      end
    end
  end

  def self.benchmark_update_safely_and_not_too_often(benchmark_state, t_now)
    unless benchmark_state && t_now - benchmark_state[:t_last] < IDSEQ_BENCH_UPDATE_FREQUENCY_SECONDS
      benchmark_state = { t_last: t_now }
      begin
        benchmark_update(t_now)
      rescue StandardError => exception
        LogUtil.log_error("Updating benchmarks failed with error: #{exception.message}", exception: exception)
      end
    end
    benchmark_state
  end

  def self.run(duration, min_refresh_interval)
    Rails.logger.info("Checking the active pipeline runs every #{min_refresh_interval} seconds over the next #{duration / 60} minutes.")
    t_now = Time.now.to_f # unixtime
    # Will try to return as soon as duration seconds have elapsed, but not any sooner.
    t_end = t_now + duration
    benchmark_state = nil
    # The duration of the longest update so far.
    max_work_duration = 0
    iter_count = 0
    t_iter_end = 0
    until @shutdown_requested
      Instrument.snippet(name: "Pipeline Iteration Data", cloudwatch_namespace: "#{Rails.env}-pipeline-monitor", extra_dimensions: [{ name: "Monitor Type", value: "Pipeline Monitor" }]) do |payload|
        before_iter_timestamp = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        iter_count += 1
        t_iter_start = t_now
        pr_ids = PipelineRun.in_progress.pluck(:id)
        num_shards = (pr_ids.count / MIN_JOBS_PER_SHARD).to_i
        num_shards = [[num_shards, MAX_SHARDS].min, 1].max
        fork_pids = []
        shard_id = 0
        while shard_id < num_shards
          pid = Process.fork { update_jobs(num_shards, shard_id, pr_ids) }
          fork_pids << pid
          shard_id += 1
        end
        fork_pids.each { |p| Process.waitpid(p) }
        # #967 finalization reconcile: catch runs whose results fully loaded (results_finalized=SUCCESS)
        # but whose finalized flag was never set -- a missed SFN completion signal leaves them stuck
        # in_progress forever, so they are excluded from bulk downloads and show a blank runtime. Finalize
        # them (grace-gated so the normal path wins first). Runs in-process on a small set. Failures are
        # logged per-run and never break the monitor iteration.
        PipelineRun.stuck_finalization.find_each do |pr|
          pr.finalize_from_completed_results!
        rescue StandardError => e
          LogUtil.log_error("[finalization-reconcile #967] failed for pr=#{pr.id}: #{e.message}", exception: e, pipeline_run_id: pr.id)
        end
        # Poll WorkflowRuns too (cg/amr/benchmark) so a POLLING sandbox advances their status;
        # a no-op in notification mode (dev/staging/prod). Runs in-process -- WR counts are small.
        update_workflow_run_jobs
        benchmark_state = benchmark_update_safely_and_not_too_often(benchmark_state, t_now)
        t_now = Time.now.to_f
        after_iter_timestamp = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        logger_iteration_data = {
          message: "Pipeline Monitor Iteration Complete",
          duration: (after_iter_timestamp - before_iter_timestamp),
          pr_id_count: pr_ids.count,
          num_shards: num_shards,
        }
        payload[:args] = { duration: duration, min_refresh_interval: min_refresh_interval }
        payload[:logger_iteration_data] = logger_iteration_data
        payload[:extra_metrics] = [
          CloudWatchUtil.create_metric_datum("Pipeline Run Count", logger_iteration_data[:pr_id_count], "Count"),
          CloudWatchUtil.create_metric_datum("Number of Shards", logger_iteration_data[:num_shards], "Count"),
        ]
        # HACK: This logger isn't really meant to deal with nested json
        #  this will appear under the message key at the top level
        Rails.logger.info(**logger_iteration_data)
        max_work_duration = [t_now - t_iter_start, max_work_duration].max
        t_iter_end = [t_now, t_iter_start + min_refresh_interval].max
      end
      break unless t_iter_end + max_work_duration < t_end

      while t_now < t_iter_end && !@shutdown_requested
        # Ensure no iteration is shorter than min_refresh_interval.
        sleep [t_iter_end - t_now, @sleep_quantum].min
        t_now = Time.now.to_f
      end
    end
    while t_now < t_end && !@shutdown_requested
      # In this case (t_end - t_now) < max_work_duration.
      sleep [t_end - t_now, @sleep_quantum].min
      t_now = Time.now.to_f
    end
    Rails.logger.info("Exited loop after #{iter_count} iterations.")
  end
end

task "pipeline_monitor", [:duration] => :environment do |_t, args|
  trap('SIGTERM') do
    CheckPipelineRuns.shutdown_requested = true
  end
  # spawn a new finite duration process every 60 minutes
  respawn_interval = 60 * 60
  # rate-limit status updates
  cloud_env = %w[development prod staging].include?(Rails.env)
  checks_per_minute = cloud_env ? 4.0 : 1.0
  # make sure the system is not overwhelmed under any cirmustances
  wait_before_respawn = cloud_env ? 5 : 30
  additional_wait_after_failure = 25

  # don't show all the SQL debug info in the logs
  Rails.logger.level = [::Logger::Severity.coerce(:info), ::Logger::Severity.coerce(Rails.logger.level)].max

  if args[:duration] == "single_iteration"
    CheckPipelineRuns.run(0, 60.0 / checks_per_minute)
  elsif args[:duration] == "finite_duration"
    CheckPipelineRuns.run(respawn_interval - wait_before_respawn, 60.0 / checks_per_minute)
  else
    # infinite duration
    if cloud_env
      Rails.logger.info("HACK: Sleeping 30 seconds on daemon startup for prior incarnations to drain.")
      sleep 30
    end
    until CheckPipelineRuns.shutdown_requested
      system("rake pipeline_monitor[finite_duration]")
      sleep wait_before_respawn
      # $CHILD_STATUS is nil if the child never spawned, and exitstatus is nil when
      # the child was terminated by a signal (e.g. SIGTERM on shutdown). Treat any
      # non-clean exit (nil status, nil/non-zero exitstatus) as a failure and back off
      # (Forgejo #388: NoMethodError undefined method `zero?' for nil).
      exit_status = $CHILD_STATUS&.exitstatus
      unless exit_status&.zero?
        sleep additional_wait_after_failure
      end
    end
  end
end
