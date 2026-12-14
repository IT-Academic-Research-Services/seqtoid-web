# Event-driven tick of the release-candidate benchmark gate (RcGateTickService).
#
# The rc-gate CronJob ticks on a schedule, and each tick moves the gate one step, so a gate used to sit
# idle until the next scheduled tick after its pipeline run or benchmark finished (about 20 of a ~45
# minute gate, measured 2026-12-14). PipelineRun and WorkflowRun enqueue this job the moment a run of
# the "RC Benchmarks" project reaches a terminal state, so the next step starts right away. The
# CronJob stays as the safety net; RcGateTickService's Redis lock keeps the two from racing.
#
# Only enqueued where the rc-gate is enabled (the chart sets RC_GATE_RESULTS_PREFIX on every pod
# then) and only for the gate's own project, so other environments and other samples never see it.
class RcGateTickJob
  extend InstrumentedJob

  @queue = :rc_gate_tick

  def self.perform
    outcome = RcGateTickService.call
    Rails.logger.info("[RcGateTickJob] #{outcome}")
  end

  # Called from model after_commit hooks. Cheap when it does not apply: an ENV check, then one
  # project lookup, and only on a run's transition to a terminal state.
  def self.enqueue_for(sample)
    return unless enabled?
    return unless sample&.project&.name == RcGateTickService::PROJECT_NAME

    Resque.enqueue(self)
  rescue StandardError => e
    # Never let the gate break a pipeline/workflow status update; the CronJob still ticks.
    Rails.logger.warn("[RcGateTickJob] could not enqueue: #{e.class}: #{e.message}")
  end

  def self.enabled?
    ENV["RC_GATE_RESULTS_PREFIX"].present?
  end
end
