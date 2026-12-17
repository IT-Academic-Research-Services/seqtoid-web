require "rails_helper"

RSpec.describe RcGateTickJob do
  let(:gate_project) { create(:project, name: RcGateTickService::PROJECT_NAME) }
  let(:other_project) { create(:project, name: "Someone else's project") }
  let(:enabled_env) { { "RC_GATE_RESULTS_PREFIX" => "s3://bench-bucket/rc-gates" } }

  before { allow(Resque).to receive(:enqueue) }

  describe ".enqueue_for" do
    it "enqueues a tick for a sample in the RC Benchmarks project where the gate is enabled" do
      ClimateControl.modify(enabled_env) { described_class.enqueue_for(create(:sample, project: gate_project)) }
      expect(Resque).to have_received(:enqueue).with(described_class)
    end

    it "ignores samples of any other project" do
      ClimateControl.modify(enabled_env) { described_class.enqueue_for(create(:sample, project: other_project)) }
      expect(Resque).not_to have_received(:enqueue)
    end

    it "does nothing where the gate is not enabled" do
      ClimateControl.modify("RC_GATE_RESULTS_PREFIX" => nil) { described_class.enqueue_for(create(:sample, project: gate_project)) }
      expect(Resque).not_to have_received(:enqueue)
    end

    it "never raises into the caller (a status update must not fail because of the gate)" do
      allow(Resque).to receive(:enqueue).and_raise(Redis::CannotConnectError)
      expect do
        ClimateControl.modify(enabled_env) { described_class.enqueue_for(create(:sample, project: gate_project)) }
      end.not_to raise_error
    end
  end

  describe ".perform" do
    it "runs one gate tick" do
      allow(RcGateTickService).to receive(:call).and_return("running")
      described_class.perform
      expect(RcGateTickService).to have_received(:call)
    end
  end

  describe "model hooks" do
    let(:sample) { create(:sample, project: gate_project) }

    before { allow(described_class).to receive(:enqueue_for) }

    it "fires when the gate's pipeline run finishes" do
      pr = create(:pipeline_run, sample: sample)
      ClimateControl.modify(enabled_env) do
        pr.update!(job_status: PipelineRun::STATUS_CHECKED, results_finalized: PipelineRun::FINALIZED_SUCCESS)
      end
      expect(described_class).to have_received(:enqueue_for).with(sample)
    end

    it "fires when the gate's pipeline run fails" do
      pr = create(:pipeline_run, sample: sample)
      ClimateControl.modify(enabled_env) { pr.update!(job_status: PipelineRun::STATUS_FAILED) }
      expect(described_class).to have_received(:enqueue_for).with(sample)
    end

    it "does not fire for a pipeline run that is still running" do
      pr = create(:pipeline_run, sample: sample)
      ClimateControl.modify(enabled_env) { pr.update!(job_status: "2.Minimap2/Diamond alignment-RUNNING") }
      expect(described_class).not_to have_received(:enqueue_for)
    end

    it "does not fire where the gate is not enabled" do
      pr = create(:pipeline_run, sample: sample)
      ClimateControl.modify("RC_GATE_RESULTS_PREFIX" => nil) do
        pr.update!(job_status: PipelineRun::STATUS_CHECKED, results_finalized: PipelineRun::FINALIZED_SUCCESS)
      end
      expect(described_class).not_to have_received(:enqueue_for)
    end

    it "fires when the gate's benchmark workflow run finishes, and not before" do
      wr = create(:workflow_run, sample: sample, workflow: WorkflowRun::WORKFLOW[:benchmark], status: WorkflowRun::STATUS[:running])
      ClimateControl.modify(enabled_env) do
        wr.update!(executed_at: Time.current)
        expect(described_class).not_to have_received(:enqueue_for)
        wr.update!(status: WorkflowRun::STATUS[:succeeded])
      end
      expect(described_class).to have_received(:enqueue_for).with(sample)
    end

    it "does not fire for a non-benchmark workflow run" do
      wr = create(:workflow_run, sample: sample, workflow: WorkflowRun::WORKFLOW[:consensus_genome], status: WorkflowRun::STATUS[:running])
      ClimateControl.modify(enabled_env) { wr.update!(status: WorkflowRun::STATUS[:succeeded]) }
      expect(described_class).not_to have_received(:enqueue_for)
    end
  end
end
