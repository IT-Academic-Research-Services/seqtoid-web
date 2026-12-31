require "rails_helper"

# The metadata CSV step must flag values too long to store, so the user can fix them before the
# upload starts (instead of the create request failing once the files are already queued).
RSpec.describe MetadataHelper, type: :helper do
  let(:project) { create(:project) }
  let!(:human) { create(:host_genome, name: "Human") }
  let(:max) { Metadatum::MAX_VALUE_LENGTH }

  before { allow(Rails.logger).to receive(:warn) }

  def captions(result)
    result[:errors].map { |group| group[:caption] }
  end

  it "reports an over-long value for an existing string field" do
    field = create(:metadata_field, name: "notes", display_name: "Notes", base_type: MetadataField::STRING_TYPE)
    project.metadata_fields << field
    sample = create(:sample, project: project, name: "sample_1", host_genome: human)
    human.metadata_fields << field unless human.metadata_fields.include?(field)

    metadata = { "headers" => %w[sample_name notes], "rows" => [["sample_1", "n" * (max + 72)]] }
    result = helper.validate_metadata_csv_for_project_samples([sample], metadata)

    expect(captions(result)).to include(a_string_matching(/1 values for "notes" \(column 2\) are too long.*#{max} characters/))
  end

  it "reports an over-long value for a column that would become a new custom field" do
    sample = create(:sample, project: project, name: "sample_1", host_genome: human)

    metadata = { "headers" => %w[sample_name brand_new_column], "rows" => [["sample_1", "n" * (max + 1)]] }
    result = helper.validate_metadata_csv_for_project_samples([sample], metadata)

    expect(captions(result)).to include(a_string_matching(/"brand_new_column" \(column 2\) are too long/))
  end

  it "accepts a value at the maximum length" do
    sample = create(:sample, project: project, name: "sample_1", host_genome: human)

    metadata = { "headers" => %w[sample_name brand_new_column], "rows" => [["sample_1", "n" * max]] }
    result = helper.validate_metadata_csv_for_project_samples([sample], metadata)

    expect(captions(result).grep(/too long/)).to be_empty
  end
end
