# Standard resources example:
# HTTP Verb   Path              Controller#Action
# GET         /photos           photos#index
# GET         /photos/new       photos#new
# POST        /photos           photos#create
# GET         /photos/:id       photos#show
# GET         /photos/:id/edit  photos#edit
# PATCH/PUT   /photos/:id       photos#update
# DELETE      /photos/:id       photos#destroy
#
# If you follow this convention, DON'T add new paths such as /photos/index.json
# or /photos/create.json (use GET /photos.json and POST /photos.json).

Rails.application.routes.draw do
  if Rails.env.development?
    mount GraphiQL::Rails::Engine, at: "/graphiql", graphql_path: "/graphql"

    # CZID-280 (#237) -- local-development sign-in without a live Auth0 tenant.
    # This route is defined ONLY inside this `Rails.env.development?` guard AND
    # only when the explicit `ALLOW_DIRECT_USER_LOGIN=true` opt-in flag is set, so
    # it is entirely absent from the route table in every deployed environment
    # (staging/production never register it -- it cannot 404-vs-exist ambiguously,
    # it simply does not exist). The deployed dev cluster runs the development
    # Rails env AND is internet-facing, so `Rails.env.development?` alone is NOT
    # sufficient: the flag is set ONLY in local docker-compose (never in any
    # deployed-env config), so the route is defined at boot ONLY for truly-local
    # runs. The action is additionally guarded at runtime (auth0#dev_login re-checks
    # the same flag and 404s otherwise). This deliberately does NOT reintroduce the
    # removed /direct_user_login backdoor (CZID-319 / #276): it takes no arbitrary
    # user_id, so it cannot be used to "become any user" -- it signs in a single
    # fixed seeded dev user.
    if ENV["ALLOW_DIRECT_USER_LOGIN"] == "true"
      get "auth0/dev_login", to: "auth0#dev_login"
    end
  end
  post "/graphql", to: "graphql#execute"
  # It's unclear what it would mean to update a background, so we disallow.
  resources :backgrounds, except: [:edit, :update] do
    get :show_taxon_dist, on: :member
  end

  get 'auth/auth0/callback/' => 'auth0#callback'
  get 'auth/failure/' => 'auth0#failure'
  namespace :auth0 do
    post :request_password_reset
    get :refresh_token
    get :background_refresh
    match :login, via: [:get, :post]
    match :logout, via: [:get, :post]
    post :logout
    get :failure
  end
  get 'users/password/new' => 'users#password_new'
  get 'users/register', to: 'users#register'

  get "identify", to: "identity#identify"
  get "enrich_token", to: "identity#enrich_token"
  get "impersonate", to: "identity#impersonate"
  get "enrich_token_for_admin", to: "identity#enrich_token_for_admin"

  resources :samples do
    member do
      get :pipeline_runs
      get :report_v2
      get :amr
      get :report_csv
      get :nonhost_fasta
      get :unidentified_fasta
      get :contigs_fasta
      get :contigs_fasta_by_byteranges
      get :contigs_sequences_by_byteranges
      get :contigs_summary
      get :results_folder
      get :raw_results_folder
      get :upload_credentials
      get :metadata
      get :taxid_contigs_download
      get :taxid_contigs_for_blast
      get :taxon_five_longest_reads
      get :coverage_viz_summary
      get :coverage_viz_data
      get :pipeline_logs

      put :reupload_source
      put :kickoff_pipeline
      put :retry_pipeline_run
      put :cancel_pipeline_run
      put :move_to_project

      post :save_metadata
      post :save_metadata_v2
      post :kickoff_workflow
    end

    collection do
      get :all
      get :bulk_import
      get :upload
      post :metadata_fields
      get :index_v2
      get :details
      get :dimensions
      get :reads_stats
      get :stats
      get :benchmark_ground_truth_files
      get :upload_allowance

      post :validate_sample_files
      post :enable_mass_normalized_backgrounds
      post :bulk_upload_with_metadata
      post :resume_upload_targets
      post :bulk_upload
      post :validate_sample_ids
      post :taxa_with_reads_suggestions
      post :taxa_with_contigs_suggestions
      post :uploaded_by_current_user
      post :bulk_kickoff_workflow_runs
      post :user_is_collaborator
      post :validate_user_can_delete_objects
      post :bulk_delete
      post :benchmark
    end
  end

  get 'samples/:id/fasta/:tax_level/:taxid/:hit_type', to: 'samples#show_taxid_fasta'
  get 'samples/heatmap', to: redirect(path: "visualizations/heatmap", status: 301)

  get 'cli_user_instructions', to: 'samples#cli_user_instructions'

  # HomeController:
  get 'all_data', to: 'home#all_data'
  get 'home', to: 'home#index'
  get 'maintenance', to: 'home#maintenance'

  # CZID-330 — export-control / Terms-of-Use attestation click-through + deny UX.
  # new/create is the click-through gate; denied is the non-bypassable deny page.
  get  'export_control_attestation',     to: 'export_control_attestations#new',    as: :new_export_control_attestation
  post 'export_control_attestation',     to: 'export_control_attestations#create', as: :export_control_attestations
  get  'export_control_denied',          to: 'export_control_attestations#denied', as: :export_control_denied

  # CZID-285 -- Layer 3 export-screening clearance flow (ships DARK). Approval is attestation + denied-party
  # screening, with NO document-IDV step. new/create is the clearance hand-off (runs the screen); denied is
  # the non-bypassable deny page.
  get  'export_control_clearance',          to: 'export_control_clearances#new',      as: :new_export_control_clearance
  post 'export_control_clearance',          to: 'export_control_clearances#create',   as: :export_control_clearances
  get  'export_control_clearance_denied',   to: 'export_control_clearances#denied', as: :export_control_clearance_denied

  # SMP-1854 — pre-account export-control SIGNUP flow (public/anonymous; dependency-free, works with JS off).
  # create is a STUB that discards the payload until the pre-account screening producer endpoint exists;
  # see ExportControlSignupsController.
  get  'export_control_signup',          to: 'export_control_signups#new',      as: :new_export_control_signup
  post 'export_control_signup',          to: 'export_control_signups#create',   as: :export_control_signups
  get  'export_control_signup/pending',  to: 'export_control_signups#pending',  as: :export_control_signup_pending

  # CZID-286 — Layer 3 device/location attestation (SERVER-SIDE verify; client SDK HELD, ships DARK).
  get  'device_location_attestation',        to: 'device_location_attestations#new',    as: :new_device_location_attestation
  post 'device_location_attestation',        to: 'device_location_attestations#create', as: :device_location_attestations
  get  'device_location_attestation_denied', to: 'device_location_attestations#denied', as: :device_location_attestation_denied

  get 'my_data', to: 'home#my_data'
  get 'page_not_found', to: 'home#page_not_found'
  get 'public', to: 'home#public'
  get 'select', to: 'home#index'
  get 'taxon_descriptions', to: 'home#taxon_descriptions'
  get 'app_configs', to: 'home#app_configs'
  get 'user_profile_form', to: 'home#user_profile_form'
  put 'workflow_version', to: 'home#set_workflow_version'
  # CZID-971 -- REGISTER-only catalog entry for the workflow publisher (token-authed, no session).
  # Distinct from `put workflow_version` above, which is admin/session-authed and also PROMOTES the
  # version by writing the app_config default. Publishing must not imply promotion.
  post 'workflow_versions', to: 'workflow_versions#create'
  # CZID-975 -- the catalog the upload flow's version dropdown reads. Session-authed like the rest of
  # the app (any signed-in user); selection is per-run for any user, not an admin feature.
  get 'workflow_versions', to: 'workflow_versions#index'
  # Machine-callable DEFAULT flip (promoter token, no session) -- the promote-to-staging pipeline's
  # hands-off equivalent of the admin `put workflow_version` above. Separate token; verifies the WDL
  # bundle exists before flipping.
  put 'workflow_versions/default', to: 'workflow_versions#set_default'
  put 'set_app_config', to: 'home#set_app_config'
  post 'feedback', to: 'home#feedback'
  post 'sign_up', to: 'home#sign_up'

  # AdminController:
  resources :admin, only: [:index] do
    collection do
      get :settings
      get 'projects/:projectId', to: 'admin#projects'
      get 'samples/:sampleId', to: 'admin#samples'
    end
  end

  # CZID-722 (Phase 2b): admin-only aggregate product-usage analytics JSON. The data
  # seam the (separate, exposed) analytics dashboard consumes. Admin-gated in the
  # controller (login_required + admin_required). Path is under /admin; the controller
  # is top-level (not Admin::) so the shared auth redirect resolves correctly.
  get 'admin/product_usage_analytics', to: 'product_usage_analytics#index'

  # Feature flags admin page (FeatureFlagsController; login_required + admin_required). Top-level
  # controller under an /admin path, like product_usage_analytics above.
  get 'admin/feature_flags', to: 'feature_flags#index', as: :admin_feature_flags
  post 'admin/feature_flags/global', to: 'feature_flags#global_state', as: :admin_feature_flags_global
  post 'admin/feature_flags/user', to: 'feature_flags#user_grant', as: :admin_feature_flags_user

  # SupportController:
  get 'faqs', to: 'support#faqs'
  # REBRAND-24: research-participant privacy notice removed; redirect old URL to /privacy
  get 'privacy_notice_for_user_research', to: redirect('/privacy')
  get 'impact', to: "support#impact"
  get 'privacy', to: 'support#privacy'
  get 'terms_changes', to: 'support#terms_changes'
  get 'terms', to: 'support#terms'
  get 'security_white_paper', to: 'support#security_white_paper'
  # Release Notes: the page and the JSON ledger it fetches on mount.
  get 'releases', to: 'support#releases'
  get 'releases_data', to: 'support#releases_data'

  resources :projects do
    member do
      get :all_users
      get :validate_project_name

      put :update_project_visibility
      put :add_user
      put :update

      post :validate_metadata_csv
      post :upload_metadata
      post :validate_sample_names
    end

    collection do
      get :metadata_fields
      get :dimensions
    end
  end

  get 'projects/:id/csv', to: 'projects#send_project_csv'
  get 'projects/:id/pipeline_versions', to: 'projects#project_pipeline_versions'
  get 'choose_project', to: 'projects#choose_project'

  get 'phylo_trees/index', to: 'phylo_trees#index'
  get 'phylo_trees/:id/show', to: 'phylo_trees#show'
  get 'phylo_trees/new', to: 'phylo_trees#new'
  post 'phylo_trees/create', to: 'phylo_trees#create'
  post 'phylo_trees/retry', to: 'phylo_trees#retry'
  get 'phylo_trees/:id/download', to: 'phylo_trees#download'
  get 'choose_taxon', to: 'phylo_trees#choose_taxon'
  get 'search_suggestions', to: 'samples#search_suggestions'
  get 'phylo_trees/validate_name', to: 'phylo_trees#validate_name'

  get 'visualizations/samples_taxons.json', to: 'visualizations#samples_taxons'
  post 'visualizations/taxa_details.json', to: 'visualizations#taxa_details'
  get 'visualizations/pathogen_flags', to: 'visualizations#pathogen_flags'
  get 'visualizations/heatmap_metrics.json', to: 'visualizations#heatmap_metrics'
  get 'visualizations/download_heatmap', to: 'visualizations#download_heatmap'
  post 'visualizations/:type/save', to: 'visualizations#save'
  get 'visualizations/:type(/:id)', to: 'visualizations#visualization'
  post 'visualizations/shorten_url', to: 'visualizations#shorten_url'
  get 'visualizations.json', to: 'visualizations#index'
  put 'visualizations/:id', to: 'visualizations#update'

  get 'amr_heatmap/amr_counts.json', to: 'amr_heatmap#amr_counts'
  get 'amr_ontology/fetch_ontology.json', to: 'amr_ontology#fetch_ontology'
  get 'amr_heatmap', to: 'amr_heatmap#index'

  get 'basespace/oauth', to: 'basespace#oauth'
  get 'basespace/projects', to: 'basespace#projects'
  get 'basespace/samples_for_project', to: 'basespace#samples_for_project'

  get 'samples/:sample_id/pipeline_viz(/:pipeline_version)', to: 'pipeline_viz#show',
                                                             constraints: { pipeline_version: /\d+\.\d+/ } # To allow period in pipeline version parameter

  resources :bulk_downloads, only: [:create, :index, :show] do
    member do
      get :presigned_output_url
    end

    collection do
      post :consensus_genome_overview_data
      post :consensus_genome_sample_metadata
      post :sample_metadata
      get :types
      get :metrics
    end
  end

  # SMP-1868: the single-use BulkDownload#access_token now travels in the X-Access-Token
  # request header (set by the s3-tar-writer caller) instead of the URL path, so it no longer
  # leaks via proxy/access logs, the Referer header, or browser history. These tokenless
  # routes own the named helpers so BulkDownload#{success,error,progress}_url generate the
  # header-based form once the rollout flag is on.
  post 'bulk_downloads/:id/success', to: 'bulk_downloads#success_with_token', as: :bulk_downloads_success
  post 'bulk_downloads/:id/error', to: 'bulk_downloads#error_with_token', as: :bulk_downloads_error
  post 'bulk_downloads/:id/progress', to: 'bulk_downloads#progress_with_token', as: :bulk_downloads_progress

  # Legacy token-in-path routes. Kept during the transition so callbacks from in-flight
  # s3-tar-writer jobs -- launched with a path-token URL baked into their command before the
  # header-based caller image rolled out -- keep working. Safe to remove once no such jobs can
  # still be running (see SMP-1868). The controller reads the token from the header first and
  # falls back to this :access_token path segment. The SMP-1751 log-mask still covers these.
  post 'bulk_downloads/:id/success/:access_token', to: 'bulk_downloads#success_with_token', as: :bulk_downloads_success_with_token
  post 'bulk_downloads/:id/error/:access_token', to: 'bulk_downloads#error_with_token', as: :bulk_downloads_error_with_token
  post 'bulk_downloads/:id/progress/:access_token', to: 'bulk_downloads#progress_with_token', as: :bulk_downloads_progress_with_token

  get 'sample_types.json', to: 'sample_types#index'

  # Routes related to SnapshotLink sharing
  get 'pub/:share_id/samples/stats.json', to: 'snapshot_samples#stats'
  get 'pub/:share_id/samples/dimensions.json', to: 'snapshot_samples#dimensions'
  get 'pub/:share_id/samples/index_v2.json', to: 'snapshot_samples#index_v2'
  post 'pub/:share_id/samples/metadata_fields', to: 'snapshot_samples#metadata_fields'
  get 'pub/:share_id/samples/:id', to: 'snapshot_samples#show'
  get 'pub/:share_id/samples/:id/report_v2', to: 'snapshot_samples#report_v2'
  get 'pub/:share_id/samples/:id/metadata', to: 'snapshot_samples#metadata'
  delete 'pub/:share_id/destroy', to: 'snapshot_links#destroy'
  post 'pub/projects/:project_id/create', to: 'snapshot_links#create'
  get 'pub/projects/:project_id/info.json', to: 'snapshot_links#info'
  get 'pub/:share_id/backgrounds', to: 'snapshot_samples#backgrounds'
  get 'pub/:share_id', to: 'snapshot_links#show'
  put 'pub/:share_id/update_background', to: 'snapshot_links#update_background'
  get 'pub/:share_id/samples/:id/coverage_viz_summary', to: 'snapshot_samples#coverage_viz_summary'
  get 'pub/:share_id/samples/:id/coverage_viz_data', to: 'snapshot_samples#coverage_viz_data'

  get 'pathogen_list(/:version)', to: 'pathogen_lists#show'

  resources :annotations, only: :create

  resources :frontend_metrics, only: :create

  # In-app self-help portal: records a user-submitted issue report with diagnostics (#440).
  resources :support_requests, only: :create

  resources :host_genomes do
    collection do
      get :index_public
    end
  end

  resources :persisted_backgrounds, only: [:index, :create]
  resources :persisted_backgrounds, only: [:update, :show], param: :projectId

  resources :users, only: [:create, :show, :edit, :update, :destroy, :index] do
    collection do
      get :feature_flags
      post :feature_flag
    end

    member do
      post :update_user_data
      post :post_user_data_to_airtable
    end
  end

  resource :metadata do
    collection do
      get :dictionary
      get :official_metadata_fields
      get :metadata_template_csv
      get :instructions
      get :metadata_for_host_genome

      post :validate_csv_for_new_samples
      post :metadata_template_csv
    end
  end

  resource :locations do
    collection do
      get :external_search
      get :sample_locations
    end
  end

  resources :workflow_runs, only: [:index, :show] do
    member do
      get :results
      get :zip_link
      get :amr_report_downloads
      get :amr_gene_level_downloads
      get :benchmark_report_downloads
      get :cg_report_downloads

      put :rerun
    end

    collection do
      post :validate_workflow_run_ids
      post :created_by_current_user
      post :consensus_genome_clade_export
      post :consensus_genome_clade_export_tree_url
      post :workflow_runs_info
      post :metadata_fields
    end
  end

  resources :phylo_tree_ngs, only: [:create, :index, :show] do
    member do
      get :download
      put :rerun
    end

    collection do
      get :new_pr_ids
      get :new_pr_info
      get :choose_taxon
      get :validate_name
    end
  end

  authenticate :auth0_user, ->(u) { u.admin? } do
    mount RESQUE_SERVER, at: "/resque"
  end

  # See health_check gem
  get 'health_check' => "health_check/health_check#index"

  # Shallow liveness probe. Rails' built-in health check renders a static 200 with NO DB / cache /
  # dependency touch (unlike /health_check, which runs standard_checks). The k8s livenessProbe uses
  # this so a dependency brownout can never restart the pod -- liveness proves the PROCESS is up;
  # readiness (/health_check) proves deps are reachable (SMP-1473). Excluded from host authorization
  # in config/application.rb so the kubelet's pod-IP Host header isn't 403'd.
  get 'up' => "rails/health#show", as: :rails_health_check

  # Chaos Engine accuracy-gate integrity probe (#810/#815) -- in-cluster only, bearer-token gated,
  # DISABLED unless CHAOS_INTEGRITY_TOKEN is set. See Internal::ChaosController.
  namespace :internal do
    get 'chaos/integrity' => 'chaos#integrity'
    # Option A: the web-role pods POST an applicant here (via the in-cluster screening Service). The
    # screening-role pods run the real engine + return the decision via a signed callback.
    post 'v1/screenings' => 'screenings#create'
    # The screening service posts its decision back here (signed). approved -> provision the account
    # (Auth0 + DB + activation email); denied -> the "unable to accept" email.
    post 'v1/screening_result' => 'screening_results#create'
  end

  get '/favicon.ico', to: proc { |_env|
    ico = File.binread(Rails.root.join('app/assets/images/seqtoid_favicon.ico'))
    [200, { 'Content-Type' => 'image/x-icon', 'Cache-Control' => 'public, max-age=86400' }, [ico]]
  }

  # Un-shorten URLs. This should go second-to-last.
  get '/:id' => "shortener/shortened_urls#show"

  # For details on the DSL available within this file, see http://guides.rubyonrails.org/routing.html
  root to: 'home#landing'
end

Rails.application.routes.named_routes.url_helpers_module.module_eval do
  def new_user_session_url
    url_for(new_user_session_path)
  end

  def new_user_session_path
    url_for(controller: :auth0, action: :login, only_path: true)
  end

  def destroy_user_session_path
    url_for(controller: :auth0, action: :logout, only_path: true)
  end
end
