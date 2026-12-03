class AppConfig < ApplicationRecord
  # CZID-330 — when this is "1", the export-control / Terms-of-Use click-through attestation gate is
  # ENFORCED: a logged-in user without a current accepted attestation is redirected to the attestation
  # page and cannot reach the app until they accept. Defaults OFF ("" / nil) so the mechanism ships
  # DARK — enforcement go-live is gated on counsel sign-off (CZID-292/335), never flipped by engineering.
  ENABLE_EXPORT_CONTROL_ATTESTATION = 'enable_export_control_attestation'.freeze
  # CZID-285/286 — when this is "1", the Layer 3 export-control gate is ENFORCED: a logged-in user without
  # a current, affirmatively-passed clearance (denied-party screening clear) is redirected
  # to the clearance flow and cannot reach the app until cleared. Defaults OFF ("" / nil) so this ships
  # DARK — go-live is gated on counsel + vendor sign-off (CZID-292/278/335), never flipped by engineering.
  ENABLE_EXPORT_CONTROL_LAYER3 = 'enable_export_control_layer3'.freeze
  # CZID-286 — when this is "1" (AND Layer 3 above is on), device/location attestation is ALSO required:
  # a cleared user must additionally hold a current, server-verified device-location attestation. Separate
  # flag so device attestation can be scoped to the highest-sensitivity flows only. Defaults OFF (dark);
  # go-live is counsel/vendor-gated. TODO(counsel/product): which flows require it.
  ENABLE_EXPORT_CONTROL_DEVICE_ATTESTATION = 'enable_export_control_device_attestation'.freeze
  # GeoComply staging test -- the STANDALONE device-location check (ExportControlDeviceLocationGate). When
  # this is "1", a logged-in user who is IN SCOPE (see DEVICE_LOCATION_CHECK_USERS) must hold a current,
  # server-verified device-location attestation. Unlike ENABLE_EXPORT_CONTROL_DEVICE_ATTESTATION it does
  # NOT require Layer 3 or an export-control clearance, so it can be tested on its own. Defaults OFF (dark).
  ENABLE_DEVICE_LOCATION_CHECK = 'enable_device_location_check'.freeze
  # JSON array naming who the standalone check applies to: user ids (42 or "User:42") and/or emails,
  # case-insensitive. ["*"] = every user. Blank/unset/unparseable = NOBODY, so turning the flag on with no
  # list changes nothing for anyone (a test cannot lock out beta testers by accident).
  DEVICE_LOCATION_CHECK_USERS = 'device_location_check_users'.freeze
  # Selects the device-location vendor ExportControl::DeviceLocationProvider resolves to: "geocomply" or
  # "reference_stub". Any unknown/blank value FAILS CLOSED to the stub (never verifies). Runtime config so
  # go-live and rollback are a row, not a deploy.
  DEVICE_LOCATION_PROVIDER = 'device_location_provider'.freeze
  # How long a verified device-location attestation stays valid, in minutes. Blank/non-positive/non-integer
  # => DeviceLocationAttestation::DEFAULT_MAX_AGE_MINUTES. TODO(counsel/product): own the value.
  DEVICE_LOCATION_ATTESTATION_MAX_AGE_MINUTES = 'device_location_attestation_max_age_minutes'.freeze
  # When "0", a verified attestation is NOT tied to the IP it was made from. Any other value (default)
  # requires a re-check when the user's IP changes, matching GeoComply's re-check-on-IP-change model.
  DEVICE_LOCATION_RECHECK_ON_IP_CHANGE = 'device_location_recheck_on_ip_change'.freeze
  # CZID-596/599 -- when this is "1", the Descartes Visual Compliance restricted-party SCREENING service
  # (export-control Layer 3) is ACTIVE: ScreeningService may call the SearchEntity API and place holds.
  # Defaults OFF ("" / nil) so the screening core ships DARK and is NEVER invoked -- ScreeningService's
  # enabled?/screen_if_enabled short-circuit to a full BYPASS (no call, no hold, normal behavior) when
  # this is off. Go-live is counsel + vendor gated (CZID-335), never flipped by engineering. This is
  # SEPARATE from ENABLE_EXPORT_CONTROL_LAYER3 (the gate flag): the screening core can be exercised in a
  # sandbox with this flag while the user-facing gate stays off.
  ENABLE_DESCARTES_SCREENING = 'enable_descartes_screening'.freeze
  # CZID-994 -- when this is "1", users may pick a PIPELINE VERSION per run (CZID-975/976): the
  # upload flow offers a version dropdown and dispatch honours the selection. Defaults OFF ("" / nil)
  # so the versioned-pipeline catalog ships DARK -- the catalog, the publisher and the registration
  # endpoint all keep working and accumulating versions, but no user-visible behavior changes and
  # every run resolves exactly as it does today (project pin / configured default).
  #
  # Gated in TWO places, because the UI is only cosmetic:
  #   - WorkflowVersionsController#index returns an empty version list, so the dropdown does not
  #     render (it is already opt-in on availableVersions.length > 0); and
  #   - Sample#selected_workflow_version returns nil, so a selection that was persisted earlier or
  #     crafted directly against the API is IGNORED at dispatch.
  # The second is the real gate; the first only keeps the UI honest.
  ENABLE_VERSIONED_PIPELINE_SELECTION = 'enable_versioned_pipeline_selection'.freeze
  # CZID-600 -- export-control Layer 3 screening POLICY config. These carry counsel's operational choices
  # (list scope, whitelist, cadence, hit-handling) as runtime config so they are drop-in without a deploy.
  # They hold NO secret values (secrets are ENV/Chamber -- see ExportControl::ScreeningPolicy). Each is
  # read through ExportControl::ScreeningPolicy and ships INERT / fail-closed by default, so the feature
  # stays dark until counsel provisions values. Go-live is counsel + vendor gated (CZID-335).
  #
  # Which Descartes RPS list-groups to search (maps to the SearchEntity srpsgroupbypass field). Accepts
  # counsel's group NAMES (comma/space/pipe separated, case-insensitive: Export, Munitions, GSA, Police,
  # Banking, International) OR the raw numerals ("12"). Blank/unset => send empty => Descartes profile
  # default. For our export-control use the relevant groups are Export (1) + Munitions (2).
  EXPORT_CONTROL_RPS_GROUPS = 'export_control_rps_groups'.freeze
  # JSON array of known-good institutional subjects to allow past a screening hold (the WL/AL allow-table
  # -- cuts false positives for established UCSF users). Each entry matches a subject_ref ("User:42") or
  # an email domain ("ucsf.edu" / "@ucsf.edu"), case-insensitive. Blank/unset => NOBODY is whitelisted
  # (fail-closed default). Example: ["ucsf.edu", "User:1"].
  EXPORT_CONTROL_SCREENING_WHITELIST = 'export_control_screening_whitelist'.freeze
  # (Removed) EXPORT_CONTROL_IDV_WHITELIST -- the document-IDV lane was retired (approval = attestation +
  # Visual Compliance denied-party screening, with NO document-IDV; legal-approved 2026-08-24). Nothing in
  # the live flow reads an IDV allow-table any more. Any live env AppConfig row named
  # 'export_control_idv_whitelist' is now inert and can be deleted operationally once this deploys.
  # Re-screen cadence in DAYS -- how long a passing screen stays valid before a re-screen is due. Blank,
  # zero, or non-positive => always re-screen (most conservative). Counsel sets the operational value.
  EXPORT_CONTROL_RESCREEN_CADENCE_DAYS = 'export_control_rescreen_cadence_days'.freeze
  # Hit-handling policy applied to a screening hold: "block" (deny outright), "hold" (place a hold and
  # await human Incident-Manager adjudication -- DEFAULT), or "report" (hold + emit a report signal).
  # Unknown/blank => "hold" (fail-closed; the policy is NEVER "allow" on a hit). Counsel owns the
  # legally-correct response to a hit.
  EXPORT_CONTROL_HIT_HANDLING = 'export_control_hit_handling'.freeze
  # CZID-599 -- per-gate-point toggles for the LIVE export-control screening gate (ExportControlScreeningGate).
  # Each turns the ScreeningService caller ON at ONE point, and ONLY when the master
  # AppConfig::ENABLE_EXPORT_CONTROL_LAYER3 is also "1". Both default OFF, so the gate hooks are a full
  # PASS-THROUGH (no screen call, no hold, normal user flow) until counsel + the license enable them.
  # Separate flags so the onboarding backstop and the result-release backstop can be turned on
  # independently. Screening is ADDITIONALLY gated by ENABLE_DESCARTES_SCREENING (screen_if_enabled), so
  # this ships triple-dark. Go-live is counsel + vendor gated (CZID-335), never flipped by engineering.
  ENABLE_EXPORT_CONTROL_SCREEN_ONBOARDING = 'enable_export_control_screen_onboarding'.freeze
  ENABLE_EXPORT_CONTROL_SCREEN_RELEASE = 'enable_export_control_screen_release'.freeze
  # SMP-1687 -- comma/space/semicolon-separated email recipient(s) notified when a screening HOLD is
  # placed (ExportControl::ComplianceNotifier). Without it a hold is SILENT: the user is blocked
  # fail-closed but nobody at UCSF is told there is something to adjudicate in the Descartes Incident
  # Manager, so the user stays blocked indefinitely. Blank/unset => NO notification is sent (inert --
  # matches the screening core's off-by-default posture; notification never blocks or breaks the
  # screening path). Carries NO secret and NO screened-party PII. Example: "export-compliance@ucsf.edu".
  EXPORT_CONTROL_COMPLIANCE_RECIPIENT = 'export_control_compliance_recipient'.freeze
  # CZID-598 -- watermark (ISO-8601 UTC string, no offset) for the Descartes Incident Manager resolution
  # poller (ResolveScreeningHolds). Records the "To" bound of the last fully-processed IMTimeStampSearch
  # window; the next poll starts its "From" here. Advanced ONLY after a reply is fully processed, so a
  # failed poll re-covers the same window (idempotent re-processing). Empty/unset => first poll uses the
  # API default 24h look-back. Inert until ENABLE_DESCARTES_SCREENING is on (the job self-skips when off).
  DESCARTES_RESOLUTION_POLL_CURSOR = 'descartes_resolution_poll_cursor'.freeze
  # CZID-285/596 -- selects the denied/restricted-party SCREENING vendor that
  # ExportControl::DeniedPartyScreeningProvider.provider_module resolves to (Path A: the
  # ExportControlClearancesController screening call). Accepts the committed provider name: "descartes"
  # routes to Providers::Descartes; "reference_stub" (or ANY unknown/blank value) FAILS CLOSED to
  # Providers::ReferenceStub, which returns PENDING => deny. Defaults to "reference_stub" so behaviour is
  # unchanged when unset, and there is NO value that opens a permissive path. Runtime-configurable so the
  # go-live switch (and rollback) is a config row, not a code deploy. Go-live is counsel + vendor gated
  # (CZID-335) and additionally requires ENABLE_DESCARTES_SCREENING for Descartes to place holds.
  EXPORT_CONTROL_SCREENING_PROVIDER = 'export_control_screening_provider'.freeze
  # Whether a DENIED sign-up applicant is sent the "unable to accept" email (UserMailer.account_creation_denied).
  # OFF by default: current instruction (2026-09-24) is that a denied applicant is sent NOTHING. Absent or
  # anything but "1" => no email; the denial is still recorded and the applicant's CZ ID transfer request is
  # still discarded. Turning this on also requires working outbound mail in the environment.
  SEND_SIGNUP_DENIAL_EMAIL = 'send_signup_denial_email'.freeze
  # Applicant status emails (SignupStatusMailer: approved / pending / denied). OFF unless "1". While off,
  # nothing is sent and nothing is stamped, so every applicant who reached a status stays eligible and is
  # emailed later by `rake signup_status_emails:send_held` (the SES cutover flow: keep this off during the
  # migration, run the rake task once mail works, then turn this on). Needs working outbound mail (SES) on
  # BOTH the web pods (approved) and the screening worker (pending, denied).
  SIGNUP_STATUS_EMAILS = 'signup_status_emails'.freeze
  # When this is "1", all requests other than the landing page will be re-directed to the maintenance page.
  DISABLE_SITE_FOR_MAINTENANCE = 'disable_site_for_maintenance'.freeze
  # When this is "1", the Video Tour banner on the landing page will be shown.
  SHOW_LANDING_VIDEO_BANNER = 'show_landing_video_banner'.freeze
  # JSON array containing the number of the stages allowed to auto restart. Ex: [1, 3]
  AUTO_RESTART_ALLOWED_STAGES = 'auto_restart_allowed_stages'.freeze
  # The ECR image to use for the s3 tar writer service. Defaults to "idseq-s3-tar-writer:latest"
  S3_TAR_WRITER_SERVICE_ECR_IMAGE = 's3_tar_writer_service_ecr_image'.freeze
  # SMP-1868 rollout flag. When this is "1", bulk-download callback URLs are generated WITHOUT the
  # access_token in the path and the token is instead passed to the s3-tar-writer job via --auth-token
  # (sent as the X-Access-Token header on each callback). Leave "0"/unset until the header-aware
  # s3-tar-writer image is deployed, otherwise the old image errors on the unknown --auth-token flag.
  # The server accepts the token from either the header or the legacy path segment regardless of this
  # flag, so in-flight callbacks are never broken.
  BULK_DOWNLOAD_CALLBACK_TOKEN_IN_HEADER = 'bulk_download_callback_token_in_header'.freeze
  # Per-user cap on concurrently RUNNING pipeline runs (PipelineDispatchThrottle): mNGS pipeline runs plus
  # consensus-genome and AMR workflow runs, counted together. When a user already has this many dispatched,
  # unfinished runs, their next runs are held in SeqtoID (dispatch_deferred_at; shown as "Queued")
  # and ReleaseDeferredPipelineRuns starts them oldest-first as earlier runs finish, so one bulk upload cannot
  # fill the shared AWS Batch queues (2026-10-19: one 2,208-sample batch held ~95% of the spot queue for a day).
  # Blank / 0 / non-integer => no cap (the behaviour before this existed). Admins are exempt.
  MAX_ACTIVE_PIPELINE_RUNS_PER_USER = 'max_active_pipeline_runs_per_user'.freeze
  # The maximum number of objects (samples or workflow runs) that can be part of one bulk download.
  MAX_OBJECTS_BULK_DOWNLOAD = 'max_objects_bulk_download'.freeze
  # The maximum number of samples that can be part of an original input files bulk download.
  # Original input file downloads are significantly bigger and slower than other downloads, so a separate limit is needed.
  MAX_SAMPLES_BULK_DOWNLOAD_ORIGINAL_FILES = 'max_samples_bulk_download_original_files'.freeze
  # When this is "1", the announcement banner on the top of the site header will be enabled.
  # Other conditions may check a time constraint.
  SHOW_ANNOUNCEMENT_BANNER = 'show_announcement_banner'.freeze
  # When this is not "", the emergency announcement banner on the top of the site header will be enabled.
  # The emergency announcement banner with display the specified message.
  SHOW_EMERGENCY_BANNER_MESSAGE = 'show_emergency_banner_message'.freeze
  # Operator-editable notice banner shown above the content of the logged-in home (My Data) page. Driven
  # entirely by AppConfig so the text/severity can be changed WITHOUT a deploy (get_app_config reads
  # through Rails.cache and AppConfig#after_save invalidates the key, so a change is picked up within the
  # cache TTL -- no pod restart). Ships OFF/empty so merging renders nothing.
  #   * ENABLED  -- "1" shows the banner; anything else ("0"/unset) hides it.
  #   * TEXT     -- the plain-text message. Empty/unset renders NOTHING (never a blank banner), regardless
  #                 of ENABLED. Rendered as PLAIN TEXT only -- never as HTML/markdown.
  #   * SEVERITY -- "info" or "warning"; maps to the SDS Callout `intent`. Any other/blank value is
  #                 treated as "info".
  USER_HOME_BANNER_ENABLED = 'user_home_banner_enabled'.freeze
  USER_HOME_BANNER_TEXT = 'user_home_banner_text'.freeze
  USER_HOME_BANNER_SEVERITY = 'user_home_banner_severity'.freeze
  # Operator-editable plain-text notice rendered next to the CZ ID data-transfer fields on the public
  # export-control signup form (SMP-1901). Driven by AppConfig so the wording can change WITHOUT a deploy
  # (same caching/no-restart behavior as the home banner above). Empty/unset renders NOTHING. Rendered as
  # PLAIN TEXT only -- never as HTML/markdown.
  CZID_TRANSFER_NOTICE_TEXT = 'czid_transfer_notice_text'.freeze
  # The ARN of the mNGS pipeline's Step Function
  SFN_MNGS_ARN = 'sfn_mngs_arn'.freeze
  SFN_ARN = 'sfn_arn'.freeze
  # The ARN of a single stage pipeline's Step Function
  SFN_SINGLE_WDL_ARN = 'sfn_single_wdl_arn'.freeze
  SFN_CG_ARN = 'sfn_cg_arn'.freeze
  # When this is "1", the COVID-19 Public Site banner on the landing page will be shown.
  SHOW_LANDING_PUBLIC_SITE_BANNER = 'show_landing_public_site_banner'.freeze
  # List of launched features still guarded by a flag.
  # Use the features rake tasks for editing this key
  LAUNCHED_FEATURES = 'launched_features'.freeze
  # Feature-flag GROUP "beta_testers" (see app/models/feature.rb). FEATURES is a JSON array of flag names
  # that are on for every member; MEMBERS is a JSON array of user ids and/or emails. Both default to empty
  # (no group flags). Edit through Feature.enable_for_group / Feature.add_to_group so changes are logged.
  FEATURE_GROUP_BETA_TESTERS_FEATURES = 'feature_group_beta_testers_features'.freeze
  FEATURE_GROUP_BETA_TESTERS_MEMBERS = 'feature_group_beta_testers_members'.freeze
  # The projects to apply the following two defaults to.
  # Stored as a JSON array of project_ids.
  # This is intended to be a temporary short-term mechanism to service critical projects with our partners.
  SUBSAMPLE_WHITELIST_PROJECT_IDS = 'subsample_whitelist_project_ids'.freeze
  # Default subsample for special biohub samples.
  SUBSAMPLE_WHITELIST_DEFAULT_SUBSAMPLE = 'subsample_whitelist_default_subsample'.freeze
  # Default max_input_fragments for special biohub samples.
  SUBSAMPLE_WHITELIST_DEFAULT_MAX_INPUT_FRAGMENTS = 'subsample_whitelist_default_max_input_fragments'.freeze
  # For controlling caching of report page
  DISABLE_REPORT_CACHING = 'disable_report_caching'.freeze
  # Set the size limit for files uploaded from S3, in gigabytes.
  S3_SAMPLE_UPLOAD_FILE_SIZE_LIMIT = 's3_sample_upload_file_size_limit'.freeze
  # Switch to enable view-only project snapshots that are visible to logged-out users.
  ENABLE_SNAPSHOT_SHARING = 'enable_snapshot_sharing'.freeze
  # Templates versions
  WORKFLOW_VERSION_TEMPLATE = "%<workflow_name>s-version".freeze
  # When this is "1", Pipeline Run status updates will be in HandleSfnNotifications instead of PipelineMonitor and ResultMonitor.
  ENABLE_SFN_NOTIFICATIONS = "enable_sfn_notifications".freeze
  # When this is "1", filtering by taxon will bypass ES and instead return a predefined set of 5 taxa. Mainly intended to be used by developers on M1 since ES is currently incompatible.
  BYPASS_ES_TAXON_SEARCH = "bypass_es_taxon_search".freeze
  # When this is "1", PipelineReportService will return the decimal type columns for rpm, percent_identity, and alignment_length (instead of the float type columns)
  PIPELINE_REPORT_SERVICE_USE_DECIMAL_TYPE_COLUMNS = "pipeline_report_service_use_decimal_type_columns".freeze
  # When this is "1", automatic account creation will be enabled.
  AUTO_ACCOUNT_CREATION_V1 = "auto_account_creation_v1".freeze
  # SMP-1709 -- when this is "1", self-service signup (a logged-out visitor creating their own
  # account from the landing page's "Register Now" form -> Mutations::CreateUser, and the
  # /users/register confirmation page) is ENABLED. When "0"/unset it is DISABLED: the closed,
  # invite-only beta provisions users (admin-created / project-shared / VC-screened), so nobody
  # can self-register. Defaults OFF (fail-closed) so any environment WITHOUT an explicit row --
  # beta/staging/prod -- disables signup; the seed (SeedResource::AppConfigs) only sets it "1" in
  # the dev stage. This is INDEPENDENT of AUTO_ACCOUNT_CREATION_V1 (which also governs the profile
  # form and self-service profile updates); this flag gates ONLY the self-service signup entry
  # points and NEVER the admin / invite / provisioned-user paths.
  SELF_SERVICE_SIGNUP_ENABLED = "self_service_signup_enabled".freeze
  # When this is "0", old unclaimed accounts will be logged in Sentry, but not deleted. (Monitor mode.)
  # When this is "1", old unclaimed accounts will be deleted. (Deletion mode.)
  ENABLE_DELETE_UNCLAIMED_USER_ACCOUNTS = "auto_delete_unclaimed_accounts".freeze
  # Folder name in S3 of latest version of CARD databases to use for AMR.
  # Initially set to "card-3.2.6-wildcard-4.0.0". Must follow pattern of
  # "card-{version}-wildcard-{version}."
  CARD_FOLDER = "card_folder".freeze
  # The default alignment config to use when dispatching an mNGS run.
  # Initially set to "2021-01-22".
  DEFAULT_ALIGNMENT_CONFIG_NAME = "default_alignment_config_name".freeze
  # When this is "1", automatically delete old BulkDownloads via scheduled job.
  AUTO_DELETE_OLD_BULK_DOWNLOADS = "auto_delete_old_bulk_downloads".freeze
  # When this is "1", the user profile form will be saved locally
  LOCAL_USER_PROFILE = "local_user_profile".freeze
  # CZID-523 -- JSON array of approved institutional email domains, e.g. ["ucsf.edu", "chanzuckerberg.com"].
  # When set to a non-empty list, new/updated user accounts must have an email whose domain matches an
  # entry (exact match or a subdomain of an entry). When unset/empty, domain enforcement is OFF and any
  # email is accepted -- so this ships DARK and is opt-in per deployment (UCSF go-live sets the list).
  # An ENV var ALLOWED_EMAIL_DOMAINS (comma-separated) is used as a fallback when this key is unset.
  ALLOWED_EMAIL_DOMAINS = "allowed_email_domains".freeze
  # SMP-1902 -- when this is "1", registration is BLOCKED for emails whose domain (or any parent domain)
  # is on the bundled disposable/temporary-inbox list (config/blocked_email_domains/disposable.txt).
  # Defaults OFF ("" / nil) so this ships DARK and is opt-in per deployment -- any email is accepted
  # until an environment flips it on after approval. An explicit allow (BLOCKED_EMAIL_DOMAIN_EXCEPTIONS
  # or the ALLOWED_EMAIL_DOMAINS allowlist) always wins over this blocklist.
  BLOCK_DISPOSABLE_EMAIL_DOMAINS = "block_disposable_email_domains".freeze
  # SMP-1902 -- when this is "1", registration is BLOCKED for emails whose domain (or any parent domain)
  # is on the bundled free personal-email list (config/blocked_email_domains/free.txt, e.g. gmail.com).
  # Defaults OFF ("" / nil) so this ships DARK and is opt-in per deployment. An explicit allow
  # (BLOCKED_EMAIL_DOMAIN_EXCEPTIONS or the ALLOWED_EMAIL_DOMAINS allowlist) always wins over this
  # blocklist.
  BLOCK_FREE_EMAIL_DOMAINS = "block_free_email_domains".freeze
  # SMP-1902 -- JSON array of email domains that are NEVER blocked, e.g. ["gmail.com", "partner.org"].
  # An entry (matched exactly or as a parent domain) overrides the disposable/free blocklists above, so
  # a specific personal/temporary domain can be waved through without disabling enforcement. Unset/empty
  # => no exceptions. This is the block-side counterpart to the ALLOWED_EMAIL_DOMAINS allowlist.
  BLOCKED_EMAIL_DOMAIN_EXCEPTIONS = "blocked_email_domain_exceptions".freeze
  # CZID-520 -- when this is "1", the EnforceDataRetention job actually deletes expired sample data
  # (routing through the vetted soft-delete -> HardDeleteObjects path). When unset/"0" the job runs in
  # DRY-RUN mode: it logs what it WOULD delete but deletes nothing. Ships OFF so retention enforcement
  # is opt-in per deployment and never fires by accident.
  ENABLE_DATA_RETENTION_ENFORCEMENT = "enable_data_retention_enforcement".freeze
  # CZID-520 -- the retention window in days. Sample runs/outputs older than this are considered expired.
  # Stored as a plain integer string, e.g. "90". When unset the job uses EnforceDataRetention::DEFAULT_
  # RETENTION_DAYS. A configured value below EnforceDataRetention::MIN_RETENTION_DAYS is rejected (the job
  # aborts without deleting) so a fat-fingered small window cannot wipe recent data.
  DATA_RETENTION_DAYS = "data_retention_days".freeze

  # Weekly per-user sample upload limits (WeeklySampleUploadLimit). Each is a positive integer number of
  # samples per week (Sunday 00:00 to Saturday 23:59:59 Pacific); unset/blank/0 = no limit on that channel,
  # so this ships OFF and is turned on per deployment.
  #   _CLI: uploads made with the SeqToID CLI (bearer-token requests).
  #   _WEB: uploads from local files in the web uploader.
  #   _S3 / _BASESPACE: web imports from S3 / BaseSpace. When unset, these share the _CLI allowance.
  #   _TOTAL: all channels combined, on top of the per-channel limits.
  # Admins are exempt; SampleUploadLimitOverride grants one user higher limits.
  UPLOAD_WEEKLY_SAMPLE_LIMIT_CLI = "upload_weekly_sample_limit_cli".freeze
  UPLOAD_WEEKLY_SAMPLE_LIMIT_WEB = "upload_weekly_sample_limit_web".freeze
  UPLOAD_WEEKLY_SAMPLE_LIMIT_S3 = "upload_weekly_sample_limit_s3".freeze
  UPLOAD_WEEKLY_SAMPLE_LIMIT_BASESPACE = "upload_weekly_sample_limit_basespace".freeze
  UPLOAD_WEEKLY_SAMPLE_LIMIT_TOTAL = "upload_weekly_sample_limit_total".freeze

  # after_save busts the key for readers inside the writing transaction; after_commit busts it again once
  # the new value is visible to everyone (and on destroy), so a concurrent reader cannot re-cache the old
  # value between the two. Rails.cache is shared (Redis) or absent (:null_store) in every environment, so
  # this reaches every pod.
  after_save :clear_cached_record
  after_commit :clear_cached_record

  def clear_cached_record
    Rails.cache.delete("app_config-#{key}")
  end
end
