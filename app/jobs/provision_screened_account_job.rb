# frozen_string_literal: true

# Option A: acts on a screening decision the standalone service posts back to the web app. APPROVED (auto
# or, later, a manual clear) provisions the account exactly as the normal signup would -- the DB user, the
# Auth0 user, and the activation ("set your password") email -- via the existing UserFactoryService.
# DENIED sends the "unable to accept" email. Idempotent: a duplicate/replayed callback for an
# already-provisioned email is a no-op, so at-least-once callback delivery never double-creates.
class ProvisionScreenedAccountJob
  extend InstrumentedJob

  @queue = :provision_screened_account

  # users.institution is VARCHAR(100), while the signup form accepts up to 200 characters. Truncate rather
  # than fail: an over-long value would raise at insert (MySQL strict mode) and leave an APPROVED applicant
  # with no account. The full value is still in the applicant's screening record.
  USER_INSTITUTION_MAX_LENGTH = 100

  # Mirrors the User name validation (app/models/user.rb): letters (incl. Latin-1 accents), apostrophes,
  # dashes and spaces only. The signup form accepts free text, so a real applicant's name can contain a
  # period ("Dr. Jane"), a digit, parentheses or a letter outside that range. Such a name must never turn a
  # CLEARED applicant into a denial, so it is normalized to the allowed set before the account is built.
  USER_NAME_ALLOWED_CHAR = /[- 'a-zA-Z\u00C0-\u00D6\u00D8-\u00F6\u00F8-\u00FF]/

  def self.enqueue(payload)
    Resque.enqueue(self, payload)
  end

  def self.perform(payload)
    new.run(payload)
  end

  def run(payload)
    account = payload['account'] || {}
    case payload['decision']
    when 'approved' then provision(account, payload['correlation_id'])
    when 'denied'   then deny(account)
    else
      Rails.logger.warn("[ProvisionScreenedAccountJob] unknown decision #{payload['decision'].inspect} for #{payload['correlation_id']}")
    end
  end

  private

  def provision(account, correlation_id)
    email = account['email'].to_s.downcase
    return if email.blank?

    # An approved screen clears the account for project sharing (users.export_control_cleared_at), whether
    # the account is new or already existed -- e.g. someone a project share created before sharing stopped
    # creating accounts, who then went through the sign-up form. The first clearance is kept.
    existing = User.find_by(email: email)
    if existing
      existing.update!(export_control_cleared_at: Time.current) if existing.export_control_cleared_at.nil?
      Rails.logger.info("[ProvisionScreenedAccountJob] #{correlation_id} already provisioned (#{email}) -- marked cleared")
      return
    end

    user = UserFactoryService.new(
      email: email,
      name: user_name_for(account, email),
      # The applicant gave their institution on the signup form and it rides through screening in the
      # account payload, but it was dropped here, so every screened account was created with none.
      institution: institution_for(account),
      # Set explicitly, as admin-created accounts are. The model allows a nil role (and nil is not an
      # admin), but a blank role on a real user is an odd state to leave behind.
      role: User::ROLE_REGULAR_USER,
      send_activation: true,
      export_control_cleared_at: Time.current
    ).call

    # SMP-1901: if this applicant asked to transfer their CZ ID data on the (accountless) signup form, copy
    # that request from the local sidecar onto the now-provisioned user, then delete the row. A missing row
    # is normal (they did not use the signup form, or it was already claimed) and must never fail
    # provisioning -- the account and activation email above have already succeeded.
    apply_czid_transfer_request(user)

    # "SeqtoID Access Approved" -- points the applicant at the separate Auth0 set-password email sent by
    # UserFactoryService above. New accounts only (an existing account was already told). Never raises;
    # no-op while the switch is off.
    ExportControl::SignupStatusEmails.approved(user) if user.present?
  rescue ActiveRecord::RecordInvalid => e
    # SMP-1902 -- the account failed model validation (e.g. a blocked personal/temporary email domain that
    # was not caught at the signup form: an admin/older screened request, or the flag flipped on after
    # submit). A validation failure is DETERMINISTIC, so a Resque retry would fail identically and leave the
    # applicant in limbo with no email. Treat it as a denial: send the decision email and stop, do not
    # re-raise. The generic error is logged (never shown to anyone) and never names which list matched.
    Rails.logger.warn(
      "[ProvisionScreenedAccountJob] #{correlation_id} provisioning rejected -- denying " \
      "(#{e.record&.errors&.full_messages&.to_sentence})"
    )
    # A cleared applicant who ends up without an account must never be silent: report which attributes
    # failed (attribute names only, never their values) so it is visible in logs and Sentry.
    ExportControl::ScreeningAudit.report_failure(
      "signup.provision_invalid", error: e, correlation_id: correlation_id,
                                  invalid_attributes: e.record&.errors&.attribute_names&.join(",")
    )
    deny(account)
  end

  def deny(account)
    email = account['email'].to_s
    return if email.blank?

    # A denied applicant is sent NOTHING by default (AppConfig::SEND_SIGNUP_DENIAL_EMAIL, off unless "1").
    if send_denial_email?
      send_denial_email(email)
    else
      Rails.logger.info("[ProvisionScreenedAccountJob] denial recorded; no email sent (denial email disabled)")
    end
    # The CZ ID transfer request is deliberately KEPT on denial (it used to be deleted here). A denial can be
    # reversed by a compliance officer, and the request is part of the applicant's record; it is cleaned up
    # by the DeleteUnclaimedUserAccounts backstop like any other unclaimed request.
  end

  def send_denial_email?
    AppConfigHelper.get_app_config(AppConfig::SEND_SIGNUP_DENIAL_EMAIL) == "1"
  end

  # Used only when the denial email is switched on. deliver_now! (bang), so a failed send RAISES: the plain
  # deliver_now honours config.action_mailer.raise_delivery_errors, which is false in the deployed
  # environments, so a rejected send simply vanished -- no log line, no Sentry event, no failed job. (In
  # env-prod every denial email was lost that way: the environment had no verified sender.) Report it, then
  # re-raise so the job lands in the Resque failure queue and can be retried once mail works. Nothing has
  # been written for a denied applicant at this point, so a retry cannot provision anything.
  def send_denial_email(email)
    UserMailer.account_creation_denied(email).deliver_now!
  rescue StandardError => e
    ExportControl::ScreeningAudit.report_failure("signup.denial_email_failed", error: e)
    raise
  end

  # The applicant's name, reduced to what the User model accepts. Each character outside the allowed set is
  # transliterated to ASCII when possible (e.g. "\u0142" -> "l") and otherwise replaced by a space; runs of
  # spaces are collapsed. Allowed accented letters are kept as typed. Falls back to the email local-part
  # (same normalization), and finally nil, which the model allows.
  def user_name_for(account, email)
    normalize_user_name(account['name']).presence ||
      normalize_user_name(email.to_s.split('@').first.to_s.tr('._+', '   ')).presence
  end

  def normalize_user_name(raw)
    raw.to_s.each_char.map do |char|
      next char if char.match?(USER_NAME_ALLOWED_CHAR)

      ascii = I18n.transliterate(char, replacement: ' ')
      ascii.each_char.all? { |c| c.match?(USER_NAME_ALLOWED_CHAR) } ? ascii : ' '
    end.join.squeeze(' ').strip
  end

  def institution_for(account)
    account['institution'].to_s.strip.presence&.slice(0, USER_INSTITUTION_MAX_LENGTH)
  end

  # Copy the local CZ ID transfer request onto the freshly provisioned user, then delete the sidecar row.
  # Its own rescue: a failure here must never break account creation (which already happened) -- worst case
  # the row is left for the 90-day backstop purge and the user keeps the column defaults.
  def apply_czid_transfer_request(user)
    return if user.blank?

    row = CzidTransferRequest.find_by(email: CzidTransferRequest.normalize_email(user.email))
    return if row.nil?

    user.update!(
      wants_czid_data_transferred: row.wants_czid_data_transferred,
      czid_account_email: row.czid_account_email
    )
    row.destroy!
  rescue StandardError => e
    Rails.logger.error("[ProvisionScreenedAccountJob] czid-transfer copy failed for user #{user&.id}: #{e.class}")
  end
end
