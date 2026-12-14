require 'rails_helper'
require 'webmock/rspec'

ONTOLOGY_BUILD_DATE = "2019-08-14".freeze

OQXB_LABEL = "oqxB".freeze
OQXB_ACCESSION = "3003923".freeze
OQXB_DESCRIPTION = "RND efflux pump conferring resistance to fluoroquinolone".freeze
OQXB_GENE_FAMILY_LABEL = "subunit of efflux pump conferring antibiotic resistance".freeze
OQXB_GENE_FAMILY_DESC = "Subunits of efflux proteins that pump antibiotic out of a cell to confer resistance.".freeze
OQXB_DRUG_CLASS_LABEL = "Fluroquinolones".freeze
OQXB_DRUG_CLASS_DESC = "The fluoroquinolones are a family of synthetic broad-spectrum antibiotics that are 4-quinolone-3-carboxylates. These compounds interact with topoisomerase II (DNA gyrase) to disrupt bacterial DNA replication, damage DNA, and cause cell death.".freeze
OQXB_PUBLICATION = "Kim HB1, Wang M, Park CH, Kim EC, Jacoby GA, Hooper DC. oqxAB encoding a multidrug efflux pump in human clinical isolates of Enterobacteriaceae. (PMID 19528276)".freeze
OQXB_GENBANK_ACCESSION = "EU370913".freeze

OQXB_ONTOLOGY = {
  "accession" => OQXB_ACCESSION,
  "label" => OQXB_LABEL,
  "synonyms" => [],
  "description" => OQXB_DESCRIPTION,
  "geneFamily" => [
    {
      "label" => OQXB_GENE_FAMILY_LABEL,
      "description" => OQXB_GENE_FAMILY_DESC,
    },
  ],
  "drugClass" => {
    "label" => OQXB_DRUG_CLASS_LABEL,
    "description" => OQXB_DRUG_CLASS_DESC,
  },
  "publications" => [
    OQXB_PUBLICATION,
  ],
  "genbankAccession" => OQXB_GENBANK_ACCESSION,
  "error" => "",
}.freeze

RSpec.describe AmrOntologyController, type: :controller do
  create_users

  # Regular Joe context
  context 'Joe' do
    # create users
    before do
      sign_in @joe
      stub_const("S3_DATABASE_BUCKET", "czid-public-references")
    end

    describe "GET ontology information" do
      let(:ontology_s3_uri) { "s3://czid-public-references/#{AmrOntologyController::S3_JSON_PREFIX}/#{AmrOntologyController::DEFAULT_CARD_FOLDER}/ontology.json" }

      context "when the s3 file is found" do
        before do
          allow(S3Util).to receive(:get_s3_file).and_return({ oqxb: OQXB_ONTOLOGY }.to_json)
        end

        it "when a matching gene name is found, should return relevant information from the Ontology JSON stored on s3" do
          json_logs = capture_logging(:warn) do
            get :fetch_ontology, params: { geneName: "Oqxb" }
          end

          expect(response.content_type).to include("application/json")
          expect(response).to have_http_status(:ok)

          json_response = JSON.parse(response.body, symbolize_names: true)
          expect(json_response).to include(label: OQXB_LABEL,
                                           accession: OQXB_ACCESSION,
                                           description: OQXB_DESCRIPTION,
                                           synonyms: [],
                                           publications: [
                                             OQXB_PUBLICATION,
                                           ],
                                           geneFamily: [
                                             {
                                               label: OQXB_GENE_FAMILY_LABEL,
                                               description: OQXB_GENE_FAMILY_DESC,
                                             },
                                           ],
                                           drugClass: {
                                             label: OQXB_DRUG_CLASS_LABEL,
                                             description: OQXB_DRUG_CLASS_DESC,
                                           },
                                           error: "")

          expect(json_logs.length).to eq(0)
        end

        it "when no matching gene is found, should return an ontology object with an error message if no match is found" do
          json_logs = capture_logging(:warn) do
            get :fetch_ontology, params: { geneName: "ImNotInCard" }
          end

          expect(response.content_type).to include("application/json")
          expect(response).to have_http_status(:ok)

          json_response = JSON.parse(response.body, symbolize_names: true)
          expect(json_response).to include(error: "No data for ImNotInCard.")

          expect(json_logs.length).to eq(0)
        end
      end

      context "when the s3 file fails to load" do
        before do
          allow(S3Util).to receive(:get_s3_file).and_return(nil)
        end

        it "return no data found, and log a warning" do
          json_logs = capture_logging(:warn) do
            get :fetch_ontology, params: { geneName: "ImNotInCard" }
          end

          expect(response.content_type).to include("application/json")
          expect(response).to have_http_status(:ok)

          json_response = JSON.parse(response.body, symbolize_names: true)
          expect(json_response).to include(error: "No data for ImNotInCard.")

          expect(json_logs.length).to eq(1)
          expect(json_logs[0]).to include(level: "warn",
                                          message: "failed to retrieve ontology from S3",
                                          payload: {
                                            s3_uri: ontology_s3_uri,
                                          })
        end
      end

      context "when the s3 file fails to parse as JSON" do
        before do
          allow(S3Util).to receive(:get_s3_file).and_return("not valid JSON")
        end

        it "return no data found, and log a warning" do
          json_logs = capture_logging(:warn) do
            get :fetch_ontology, params: { geneName: "ImNotInCard" }
          end

          expect(response.content_type).to include("application/json")
          expect(response).to have_http_status(:ok)

          json_response = JSON.parse(response.body, symbolize_names: true)
          expect(json_response).to include(error: "No data for ImNotInCard.")

          expect(json_logs.length).to eq(1)
          expect(json_logs[0]).to include(level: "error",
                                          error: hash_including(
                                            :message,
                                            :stack,
                                            kind: JSON::ParserError.name
                                          ),
                                          message: start_with(JSON::ParserError.name),
                                          payload: {
                                            message: "fetch_ontology_from_s3: failed to parse ontology as JSON from s3_uri [#{ontology_s3_uri}]",
                                            s3_uri: ontology_s3_uri,
                                          })
        end
      end
    end
  end
end
