require 'rails_helper'

# A metadata value longer than the raw_value / string_validated_value columns (varchar(255)) must fail
# model validation. Before the fix the length check ran before set_validated_values filled
# string_validated_value, so it saw nil, passed, and MySQL raised ActiveRecord::ValueTooLong -- which
# turned a web upload's bulk_upload_with_metadata into a 500.
RSpec.describe Metadatum, type: :model do
  let(:max) { Metadatum::MAX_VALUE_LENGTH }
  let(:too_long_message) { ErrorHelper::MetadataValidationErrors.value_too_long(max) }

  before do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache.lookup_store(:memory_store))
  end

  context "with a string field" do
    let(:field) { create(:metadata_field, name: "notes", base_type: MetadataField::STRING_TYPE) }
    let(:sample) { create(:sample, metadata_fields: {}) }

    before { sample.host_genome.metadata_fields << field }

    def build_metadatum(value)
      Metadatum.new(raw_value: value, sample: sample, metadata_field: field, key: field.name)
    end

    it "accepts a value at the maximum length" do
      expect(build_metadatum("a" * max)).to be_valid
    end

    it "rejects a value one character over the maximum on a NEW record" do
      metadatum = build_metadatum("a" * (max + 1))
      expect(metadatum).not_to be_valid
      expect(metadatum.errors[:value_too_long]).to eq([too_long_message])
    end

    it "raises RecordInvalid, not a database error, when saving an over-long value" do
      expect { build_metadatum("a" * (max + 72)).save! }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "reports a too-long value as a failed instance from bulk_import instead of raising" do
      results = Metadatum.bulk_import([build_metadatum("a" * (max + 72))], validate: true)
      expect(results.failed_instances.size).to eq(1)
      expect(Metadatum.count).to eq(0)
    end
  end

  context "with a location field" do
    let(:field) { create(:metadata_field, name: "collection_location_v2", base_type: MetadataField::LOCATION_TYPE) }
    let(:sample) { create(:sample, metadata_fields: {}) }

    before { sample.host_genome.metadata_fields << field }

    it "does not count the raw location JSON, which is discarded before saving" do
      location = create(:location, osm_id: 200, locationiq_id: 101)
      allow(Location).to receive(:find_or_new_by_fields).and_return(location)
      long_json = JSON.dump(name: "United States, USA", locationiq_id: 101, padding: "x" * (max + 50))

      metadatum = Metadatum.new(raw_value: long_json, sample: sample, metadata_field: field, key: field.name)
      expect(metadatum).to be_valid
      expect(metadatum.raw_value).to be_nil
    end
  end
end
