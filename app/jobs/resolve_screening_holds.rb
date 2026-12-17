# frozen_string_literal: true

# CZID-598 (Export-control Layer 3 / #285) -- the Descartes Incident Manager RESOLUTION poller. This is
# the async second phase of the two-phase screening model: SearchEntity (CZID-596) places a HOLD on a
# hit; a HUMAN compliance officer then adjudicates the alert in Descartes Incident Manager; this
# scheduled Resque job polls IMTimeStampSearch on an interval, pulls the verdicts back, and RELEASES or
# KEEPS-HELD each matching hold per the IM lifecycle (API design doc #595, Section 4.3).
#
# ============================ OFF-BY-DEFAULT / SELF-SKIP ============================
# perform SELF-SKIPS (returns immediately, no network, no writes) unless BOTH:
#   1. AppConfig::ENABLE_DESCARTES_SCREENING == "1" (the same flag that gates ScreeningService), AND
#   2. the ResolutionClient is configured (endpoint + credentials present in the env).
# With the flag off -- the default -- the schedule entry fires but this job is a pure no-op, so the
# feature is indistinguishable from not existing. There is NO live release path on the default config.
#
# ============================ FAIL-CLOSED ============================
# A hold is RELEASED only on an explicit terminal-clear verdict (Cleared / False Hit / CRI Auto-Clear).
# Every other status (DS New / Actioned / Escalated / True Hit / Closed / unknown) KEEPS the hold in
# force. Any transport/parse/credential error raises out of the client and is logged; the watermark is
# NOT advanced, so the same window is re-polled next run. No verdict is ever inferred from an error.
#
# ============================ ERROR-HOLD RETRY ============================
# Each run first calls ExportControl::ScreeningRetry, which re-screens signups held on a fail-closed
# vendor ERROR (with backoff), so every applicant reaches Visual Compliance. It shares this schedule entry
# and queue (and the same per-env schedule exclusion) on purpose.
#
# ============================ IDEMPOTENT ============================
# Re-processing the same verdict is a no-op: Hold#release! keeps the first release timestamp, and
# incident_id is written only when absent. Safe to re-run over an overlapping window.
class ResolveScreeningHolds
  extend InstrumentedJob

  @queue = :resolve_screening_holds

  # IM lifecycle status -> disposition. Only these three terminal-clear states release a hold; True Hit
  # is a terminal DENY (keep held, record); everything else (incl. unknown) is non-terminal -> keep held.
  # This mapping is policy (counsel-owned per design doc Section 6, Q4); encoded here fail-closed.
  RELEASE_STATUSES = ['Cleared', 'False Hit', 'CRI Auto-Clear'].freeze
  DENY_STATUSES = ['True Hit'].freeze

  # Default look-back for the very first poll (no watermark yet). Matches the API's own empty-window
  # behavior (past 24h) but sent explicitly so the window is deterministic and logged.
  DEFAULT_LOOKBACK = 24.hours

  def self.perform
    new.run
  end

  def run
    unless enabled?
      Rails.logger.info('[ResolveScreeningHolds] skipped: ENABLE_DESCARTES_SCREENING is off')
      return
    end

    unless client.configured?
      Rails.logger.info('[ResolveScreeningHolds] skipped: Descartes RPS resolution endpoint not configured')
      return
    end

    # Re-screen signups whose screen errored (Visual Compliance never saw them). Never raises, so a retry
    # problem cannot stop the verdict poll below.
    ExportControl::ScreeningRetry.run

    time_from = poll_from
    time_to = Time.now.utc

    verdicts = client.poll(time_from: time_from, time_to: time_to)
    processed = verdicts.sum { |verdict| process_verdict(verdict) }

    # Advance the watermark ONLY after the whole reply is processed without raising (fail-closed).
    advance_cursor(time_to)
    Rails.logger.info(
      "[ResolveScreeningHolds] window #{fmt(time_from)}..#{fmt(time_to)} " \
      "verdicts=#{verdicts.size} applied=#{processed}"
    )
  rescue StandardError => e
    # Do NOT advance the cursor -- the same window is re-polled next run. Never release on error.
    LogUtil.log_error('[ResolveScreeningHolds] poll failed; holds left in force, watermark not advanced',
                      exception: e)
    raise e
  end

  # Map an IM status to :release / :deny / :keep_held (public so the mapping is unit-testable). Unknown
  # statuses fall through to :keep_held (fail-closed).
  def self.disposition_for(status)
    return :release if RELEASE_STATUSES.include?(status)
    return :deny if DENY_STATUSES.include?(status)

    :keep_held
  end

  private

  def enabled?
    AppConfigHelper.get_app_config(AppConfig::ENABLE_DESCARTES_SCREENING) == '1'
  end

  def client
    @client ||= ExportControl::Descartes::ResolutionClient.new
  end

  # Process one verdict against the matching screening_results + holds. Returns 1 if it mapped to a
  # known screening row (applied), else 0. Idempotent.
  def process_verdict(verdict)
    results = correlate(verdict)
    return 0 if results.empty?

    disposition = self.class.disposition_for(verdict.shstatus)
    results.each { |screening_result| apply(screening_result, verdict, disposition) }
    1
  end

  # Correlate a verdict to its screening_results row(s). Primary key is sdistributedid == SHresult id
  # (the shared audit-record id). Secondary is soptionalid == SHoptid, but only when SHoptid is a real
  # table-keyed reference -- "0" is a permitted-but-ambiguous Compliance Manager value we never match on.
  def correlate(verdict)
    if verdict.shresult_id.present?
      by_dist = ScreeningResult.where(sdistributedid: verdict.shresult_id)
      return by_dist.to_a if by_dist.exists?
    end

    optid = verdict.shoptid
    return [] if optid.blank? || optid == '0'

    # SMP-1694 (gap C-128): soptionalid is table-keyed to users.id, so `where(soptionalid: optid)` alone
    # matches EVERY screen ever performed for that user -- and apply() would then release the active hold
    # on each one, letting a single verdict clear holds from wholly unrelated screens. This fallback is
    # reached only when the exact sdistributedid match failed (blank id on a clean screen, or a
    # Compliance-Manager-originated verdict), so we cannot pin the verdict to one screen precisely. Narrow
    # to the SINGLE most-recent screen for the user that is still actively held -- the one awaiting
    # adjudication. Fail-closed: a verdict can now release at most that one hold; if it was actually for an
    # older screen, that screen just stays held until its own verdict arrives. Releasing FEWER holds is
    # always safe; releasing too many is the bug this closes.
    screen = ScreeningResult.where(soptionalid: optid)
                            .where(id: Hold.active.select(:screening_result_id))
                            .latest_first
                            .first
    screen ? [screen] : []
  end

  def apply(screening_result, verdict, disposition)
    record_incident(screening_result, verdict)
    holds = Hold.for_subject(screening_result.subject_ref).active
                .where(screening_result_id: screening_result.id)

    case disposition
    when :release
      holds.each { |hold| hold.release!(resolution_status: verdict.shstatus, incident_id: verdict.shresult_id) }
      Rails.logger.info(
        "[ResolveScreeningHolds] RELEASE subject=#{screening_result.subject_ref} " \
        "status=#{verdict.shstatus} incident=#{verdict.shresult_id}"
      )
      # Piece 5b: a cleared hold approves the held signup -- drive the account-provisioning callback.
      drive_signup_callback(screening_result.subject_ref, decision: PendingSignup::DECISION_APPROVED,
                                                          screening_result: screening_result, holds: holds, verdict: verdict)
    when :deny
      # Terminal deny -- keep the hold in force and record the adjudication durably on
      # the hold (reviewed-and-denied), not just in the log. No release, ever.
      holds.each { |hold| hold.deny!(resolution_status: verdict.shstatus, incident_id: verdict.shresult_id) }
      Rails.logger.warn(
        "[ResolveScreeningHolds] TRUE HIT kept-held subject=#{screening_result.subject_ref} " \
        "incident=#{verdict.shresult_id}"
      )
      # Piece 5b: a True Hit denies the held signup -- drive the denied callback (no account is created).
      drive_signup_callback(screening_result.subject_ref, decision: PendingSignup::DECISION_DENIED,
                                                          screening_result: screening_result, holds: holds, verdict: verdict)
    else
      # Non-terminal (DS New / Actioned / Escalated / Closed / unknown) -- leave held, no-op.
      Rails.logger.info(
        "[ResolveScreeningHolds] keep-held subject=#{screening_result.subject_ref} " \
        "status=#{verdict.shstatus} incident=#{verdict.shresult_id}"
      )
    end
  end

  # Piece 5b -- the poller->callback hook. When a hold resolves (release=approved / deny=denied), find the
  # applicant signup held for this subject and POST the signed decision callback to the web app, which
  # provisions (approved) or emails a rejection (denied). Idempotent + fail-open on the RESOLUTION path:
  #   - No held signup (a non-signup screen, or already resolved) -> nothing to do.
  #   - The callback is posted BEFORE resolve!, so a transport failure leaves the signup PENDING and it is
  #     retried on the next poll; the web provisioning is itself idempotent (User.exists?), so a replay is
  #     safe. A callback failure NEVER breaks the hold resolution (its own rescue).
  #   - A DENIED signup is moved to denied_signups (archive_denied!) rather than kept as a resolved row, so
  #     the denied applicant is retained as a compliance record.
  def drive_signup_callback(subject_ref, decision:, screening_result: nil, holds: [], verdict: nil)
    signup = PendingSignup.pending_for(subject_ref)
    if signup.nil?
      reconcile_auto_denial(subject_ref, decision: decision, verdict: verdict)
      return
    end

    url = signup.callback_url.presence
    return if url.blank?

    # Forward the held account on BOTH decisions: approved provisions from it; denied needs the email so the
    # callback receiver can send UserMailer.account_creation_denied (deny reads only the email).
    account = signup.account_payload
    body = JSON.dump(
      {
        screening_id: signup.screening_id,
        correlation_id: subject_ref,
        decision: decision,
        path: 'manual',
        account: account,
      }.compact
    )
    ExportControl::ScreeningServiceClient.post_signed(url, body)
    if decision == PendingSignup::DECISION_DENIED
      hold = Array(holds).first
      denied = signup.archive_denied!(
        reason: hold&.reason || Hold::REASON_SCREENING_HIT,
        decided_by: DeniedSignup::DECIDED_BY_OFFICER,
        resolution_status: verdict&.shstatus,
        screening_result_id: screening_result&.id,
        hold_id: hold&.id
      )
      # "SeqtoID Access Request Denied". Never raises; no-op while the switch is off.
      ExportControl::SignupStatusEmails.denied(denied)
    else
      signup.resolve!(decision: decision)
    end
    Rails.logger.info("[ResolveScreeningHolds] signup callback posted subject=#{subject_ref} decision=#{decision}")
  rescue StandardError => e
    # Leave the signup pending (retried next poll); never break the hold resolution.
    LogUtil.log_error('[ResolveScreeningHolds] signup callback failed; left pending for retry',
                      exception: e)
  end

  # No pending signup: the applicant may have been AUTO-DENIED (sanctioned jurisdiction) and archived in
  # denied_signups. New screens are never auto-denied (Visual Compliance decides everything), so this only
  # reconciles legacy auto-denials archived before that change. An officer CLEAR reverses that auto-denial -- post the approved callback from the archived
  # account and stamp the reinstatement (the row is kept as history). An officer True Hit confirms it -- record
  # the officer's resolution on the archive; the applicant was already sent the denial, so nothing is re-posted.
  # Same posture as the pending path: the callback is posted BEFORE the stamp, so a transport failure leaves
  # the row un-reinstated and the next poll retries; provisioning is idempotent on the web side.
  def reconcile_auto_denial(subject_ref, decision:, verdict:)
    denied = DeniedSignup.for_subject(subject_ref).not_reinstated
                         .where(decided_by: DeniedSignup::DECIDED_BY_AUTO).order(id: :desc).first
    if denied.nil?
      alert_unmatched_verdict(subject_ref, decision: decision, verdict: verdict)
      return
    end

    if decision == PendingSignup::DECISION_DENIED
      denied.update!(resolution_status: verdict&.shstatus)
      return
    end

    url = denied.callback_url.presence
    return if url.blank?

    body = JSON.dump(
      {
        screening_id: denied.screening_id,
        correlation_id: subject_ref,
        decision: PendingSignup::DECISION_APPROVED,
        path: 'manual',
        account: denied.account_payload,
      }.compact
    )
    ExportControl::ScreeningServiceClient.post_signed(url, body)
    denied.update!(reinstated_at: Time.current, reinstated_by: "officer:#{verdict&.shstatus}",
                   resolution_status: verdict&.shstatus)
    Rails.logger.info("[ResolveScreeningHolds] auto-denial REINSTATED subject=#{subject_ref} status=#{verdict&.shstatus}")
  rescue StandardError => e
    LogUtil.log_error('[ResolveScreeningHolds] auto-denial reinstatement failed; left for retry', exception: e)
  end

  # A terminal officer verdict for a SIGNUP that has nothing on our side to act on -- no pending signup and no
  # archived denial, in any state -- means an applicant fell through: the officer decided, and no account
  # will be created or denial recorded. That used to be a silent `return`. Alert (identifiers only) so it is
  # followed up. Re-polls of an already-handled verdict find the resolved/archived row and stay quiet, and
  # non-signup screens (User:<id> backstop re-screens) never had a signup to begin with.
  def alert_unmatched_verdict(subject_ref, decision:, verdict:)
    return unless subject_ref.to_s.start_with?('Signup:')
    return if PendingSignup.for_subject(subject_ref).exists? || DeniedSignup.for_subject(subject_ref).exists?

    ExportControl::ScreeningAudit.report_failure(
      'signup.verdict_unmatched',
      subject_ref: subject_ref, decision: decision, resolution_status: verdict&.shstatus,
      incident_id: verdict&.shresult_id
    )
  end

  # Stamp the IM audit-record id on the screen (evidence). Idempotent: written only when absent so a
  # re-poll of the same verdict does not churn the row.
  def record_incident(screening_result, verdict)
    return if verdict.shresult_id.blank? || screening_result.incident_id.present?

    # Deliberate single-column audit stamp: no callbacks/validations wanted, and it
    # must not churn updated_at on an idempotent re-poll of the same verdict.
    screening_result.update_column(:incident_id, verdict.shresult_id) # rubocop:disable Rails/SkipsModelValidations
  end

  # The "From" bound: the persisted watermark, or DEFAULT_LOOKBACK ago on the first ever poll. The cursor
  # is stored as an offset-less UTC ISO-8601 string (the API's format), so it MUST be parsed as UTC --
  # a naive Time.parse would misread it as local time and shift the window.
  def poll_from
    cursor = AppConfigHelper.get_app_config(AppConfig::DESCARTES_RESOLUTION_POLL_CURSOR)
    return DEFAULT_LOOKBACK.ago.utc if cursor.blank?

    Time.use_zone('UTC') { Time.zone.parse(cursor) }&.utc || DEFAULT_LOOKBACK.ago.utc
  rescue ArgumentError
    DEFAULT_LOOKBACK.ago.utc
  end

  def advance_cursor(time_to)
    AppConfigHelper.set_app_config(AppConfig::DESCARTES_RESOLUTION_POLL_CURSOR, fmt(time_to))
  end

  def fmt(time)
    ExportControl::Descartes::ResolutionClient.format_time(time)
  end
end
