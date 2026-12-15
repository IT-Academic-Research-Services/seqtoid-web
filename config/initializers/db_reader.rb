# frozen_string_literal: true

# Opt-in read replica for the primary database.
#
# WHY: the Discovery aggregates (project list, project/sample dimensions, sample stats, visualizations)
# are large GROUP_CONCAT / COUNT DISTINCT queries. On 2026-12-14 one all_data page load fired ~8 of them
# at once on the WRITER, Aurora ran low on memory before Serverless could scale, and its OOM avoidance
# killed ~300 connections ("Lost connection to server during query") for every user, writes included.
# Running those reads on the reader instance keeps that load off the writer.
#
# Enabled only when RDS_READER_ADDRESS is set (the cluster's reader endpoint). Unset -> no reading role
# is registered, DbReader.with_reader just yields, and every query stays on the primary exactly as
# before. ScreeningRecord keeps its own connects_to and is not touched.
#
# The test env always registers the role (pointing at the test DB) so every spec of a reader action runs
# under prevent_writes: a write that sneaks into one of those actions fails CI instead of prod. With
# transactional fixtures Rails shares the writer's connection with the reading pool, so specs see their
# own fixture rows.
module DbReader
  def self.enabled?
    ENV["RDS_READER_ADDRESS"].present? || Rails.env.test?
  end

  # Runs the block on the reader. Writes inside raise ActiveRecord::ReadOnlyError (prevent_writes).
  def self.with_reader(&block)
    return yield unless enabled?

    ActiveRecord::Base.connected_to(role: :reading, &block)
  end

  def self.connect!
    ActiveRecord::Base.connects_to(database: { writing: :primary, reading: :primary_replica })
  end
end

ActiveSupport.on_load(:active_record) do
  DbReader.connect! if DbReader.enabled?
end
