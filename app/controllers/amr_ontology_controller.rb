class AmrOntologyController < ApplicationController
  S3_JSON_PREFIX = "card".freeze
  DEFAULT_CARD_FOLDER = "card-3.2.6-wildcard-4.0.0".freeze

  def fetch_ontology
    gene_name = params[:geneName]
    ontology = {
      "accession" => "",
      "synonyms" => [],
      "description" => "",
      "geneFamily" => [],
      "dnaAccession" => nil,
      "proteinAccession" => nil,
      "error" => "",
    }
    ontology_json_key = fetch_current_ontology_file_key
    card_entry = fetch_ontology_entry(ontology_json_key, gene_name)

    if card_entry.key?("label") # present in every ontology entry
      card_entry.each do |property, description|
        ontology[property] = description
      end
      unless card_entry.key?("description")
        ontology["description"] = "No description available for #{gene_name}."
      end
    else
      ontology["error"] = "No data for #{gene_name}."
    end
    render json: ontology
  end

  private

  def fetch_current_ontology_file_key
    latest_ontology_version = get_app_config(AppConfig::CARD_FOLDER, DEFAULT_CARD_FOLDER)
    "#{S3_JSON_PREFIX}/#{latest_ontology_version}/ontology.json"
  end

  def fetch_ontology_from_s3(s3_uri)
    # TODO: Very inefficient to load an entire JSON file from S3, in order to extract a single value.
    #  But caching the entire file might overload the cache, as it is 7+ MB
    Rails.logger.info(
      "retrieving ontology from S3",
      s3_uri: s3_uri
    )
    ontology = S3Util.get_s3_file(s3_uri).presence

    unless ontology
      Rails.logger.warn("failed to retrieve ontology from S3", s3_uri: s3_uri)
      return {}
    end

    ontology = JSON.parse(ontology)
    Rails.logger.info(
      "successfully retrieved ontology from S3 with keys [#{ontology.keys.length}]",
      # ontology: ontology, # Do not uncomment unless you like pain; the ontology file is 7+ MB in size
      s3_uri: s3_uri
    )
    ontology
  rescue JSON::ParserError => e
    LogUtil.log_exception(
      e,
      message: "fetch_ontology_from_s3: failed to parse ontology as JSON from s3_uri [#{s3_uri}]",
      s3_uri: s3_uri
    )
    return {}
  end

  def fetch_ontology_entry(s3_key, gene_name)
    # TODO: is expiration of 1.day too short, too long, or just right?
    Rails.cache.fetch(['amr_ontology', s3_key, gene_name.downcase], skip_nil: true, expires_in: 1.day) do
      ontology = fetch_ontology_from_s3("s3://#{S3_DATABASE_BUCKET}/#{s3_key}")
      # For deprecated AMR pipeline, the first letter of the gene name may have been uppercased
      ontology[gene_name] || ontology[gene_name[0].downcase + gene_name[1..-1]] || {}
    end
  end
end
