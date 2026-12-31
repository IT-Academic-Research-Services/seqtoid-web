require 'rails_helper'

# GET /projects/:id/pipeline_versions feeds the upload page's version labels. One workflow whose
# project pin cannot resolve must not take the others down with it.
RSpec.describe ProjectsController, type: :controller do
  create_users

  let(:project) { create(:project, users: [@joe]) }
  let(:amr) { WorkflowRun::WORKFLOW[:amr] }
  let(:short_read_mngs) { WorkflowRun::WORKFLOW[:short_read_mngs] }

  before do
    sign_in @joe
    allow(VersionRetrievalService).to receive(:call) { |_project_id, workflow| "#{workflow}-ok" }
  end

  def project_pipeline_versions
    get :project_pipeline_versions, params: { id: project.id }
    JSON.parse(response.body)["projectPipelineVersions"]
  end

  it "returns a version for every workflow when all resolve" do
    versions = project_pipeline_versions

    expect(response).to have_http_status(:ok)
    expect(versions[amr]).to eq("#{amr}-ok")
    expect(versions[short_read_mngs]).to eq("#{short_read_mngs}-ok")
  end

  it "returns null for only the workflow whose version cannot resolve" do
    allow(VersionRetrievalService).to receive(:call).with(project.id, amr)
                                                    .and_raise(ErrorHelper::VersionControlErrors.workflow_version_not_found(amr, "0"))

    versions = project_pipeline_versions

    expect(response).to have_http_status(:ok)
    expect(versions[amr]).to be_nil
    expect(versions[short_read_mngs]).to eq("#{short_read_mngs}-ok")
    expect(versions[AlignmentConfig::NCBI_INDEX]).to eq("#{AlignmentConfig::NCBI_INDEX}-ok")
  end

  it "returns null for a pin on a locked version" do
    allow(VersionRetrievalService).to receive(:call).with(project.id, amr)
                                                    .and_raise(ErrorHelper::VersionControlErrors::WorkflowVersionLockedError, "locked")

    versions = project_pipeline_versions

    expect(response).to have_http_status(:ok)
    expect(versions[amr]).to be_nil
  end

  it "resolves a real amr pin of \"0\" (CZ ID import) to null and keeps the rest" do
    create(:workflow_version, workflow: amr, version: "1.4.2", runnable: true, deprecated: false)
    create(:project_workflow_version, project: project, workflow: amr, version_prefix: "0")
    allow(VersionRetrievalService).to receive(:call).with(project.id, amr).and_call_original

    versions = project_pipeline_versions

    expect(response).to have_http_status(:ok)
    expect(versions[amr]).to be_nil
    expect(versions[short_read_mngs]).to eq("#{short_read_mngs}-ok")
  end

  it "still raises errors that are not version errors" do
    allow(VersionRetrievalService).to receive(:call).with(project.id, amr)
                                                    .and_raise(ActiveRecord::StatementInvalid, "db down")

    expect { get :project_pipeline_versions, params: { id: project.id } }.to raise_error(ActiveRecord::StatementInvalid)
  end
end
