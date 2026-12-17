require 'rails_helper'

# bulk_upload_with_metadata creates each sample, then saves its metadata. When a metadatum fails to save,
# the sample must not be kept: the web uploader reports the errors and never uploads files for it, so a
# kept sample sat in "created" until the stalled-upload sweep marked it LOCAL_UPLOAD_FAILED -- and its
# name then blocked the user's retry (sample names are unique per project).
RSpec.describe "POST /samples/bulk_upload_with_metadata with metadata that fails to save", type: :request do
  create_users

  let(:project) { create(:public_project, users: [@joe]) }
  let(:host_genome) { create(:host_genome) }
  let(:bad_name) { "metadata_failure_sample" }
  let(:good_name) { "metadata_ok_sample" }
  let!(:forced_field) do
    create(:metadata_field,
           name: "forced_option_field",
           base_type: MetadataField::STRING_TYPE,
           force_options: 1,
           options: JSON.dump(["Alpha", "Beta"]))
  end

  def sample_params(name)
    {
      host_genome_id: host_genome.id,
      host_genome_name: host_genome.name,
      input_files_attributes: [
        {
          source_type: "local",
          source: "#{name}_R1.fastq.gz",
          parts: "#{name}_R1.fastq.gz",
          upload_client: "web",
          file_type: "fastq",
        },
      ],
      name: name,
      project_id: project.id,
      do_not_process: false,
      workflows: [WorkflowRun::WORKFLOW[:short_read_mngs]],
    }
  end

  before do
    sign_in @joe
    stub_const("SAMPLES_BUCKET_NAME", "metadata-failure-samples-bucket")
    create(:app_config, key: AppConfig::DEFAULT_ALIGNMENT_CONFIG_NAME, value: "2021-01-22")
    create(:alignment_config, name: AlignmentConfig.default_name)
    create(:workflow_version, workflow: AlignmentConfig::NCBI_INDEX, version: AlignmentConfig.default_name)
    host_genome.metadata_fields << forced_field
    project.metadata_fields << forced_field
    # Destroying a sample cleans up its S3 prefix; not what is under test.
    allow(S3Util).to receive(:delete_s3_prefix)
    allow(S3Util).to receive(:abort_multipart_uploads)
  end

  it "destroys only the sample whose metadata failed and names it in errored_sample_names" do
    post "/samples/bulk_upload_with_metadata", params: {
      samples: [sample_params(bad_name), sample_params(good_name)],
      metadata: {
        bad_name => { "forced_option_field" => "Not An Option" },
        good_name => { "forced_option_field" => "Alpha" },
      },
      client: "web",
      format: :json,
    }

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)

    expect(Sample.find_by(name: bad_name)).to be_nil
    expect(body["errored_sample_names"]).to eq([bad_name])
    expect(body["errors"]).to include(ErrorHelper::SampleUploadErrors.metadata_not_saved("name" => bad_name))
    expect(body["errors"]).to include(ErrorHelper::MetadataUploadErrors.save_error("forced_option_field", "Not An Option"))

    kept = Sample.find_by(name: good_name)
    expect(kept).to be_present
    expect(body["sample_ids"]).to eq([kept.id])
    expect(body["samples"].pluck("name")).to eq([good_name])
  end

  it "returns an empty errored_sample_names list when every sample is kept" do
    post "/samples/bulk_upload_with_metadata", params: {
      samples: [sample_params(good_name)],
      metadata: { good_name => { "forced_option_field" => "Beta" } },
      client: "web",
      format: :json,
    }

    body = JSON.parse(response.body)
    expect(body["errors"]).to eq([])
    expect(body["errored_sample_names"]).to eq([])
    expect(Sample.find_by(name: good_name)).to be_present
  end
end
