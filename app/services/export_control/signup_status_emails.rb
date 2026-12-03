# frozen_string_literal: true

module ExportControl
  # Sends the applicant status emails (SignupStatusMailer) and records each send on the record it belongs
  # to, so an applicant gets each status email once and anything not sent can be sent later.
  #
  #   pending  -> PendingSignup.status_email_sent_at  (screening worker, when a signup is held for review)
  #   denied   -> DeniedSignup.status_email_sent_at   (screening worker, when an officer denies)
  #   approved -> User.signup_approved_email_sent_at  (web, when a screened account is created)
  #
  # SWITCH: AppConfig::SIGNUP_STATUS_EMAILS. Off (the default) => nothing is sent and nothing is stamped,
  # so the applicant stays eligible. After the SES cutover, `rake signup_status_emails:send_held` sends the
  # backlog (dry run by default), then the switch is turned on for live sends.
  #
  # NEVER raises into the caller: a mail failure must not break screening, hold resolution or provisioning.
  # A failed send is reported (ScreeningAudit -> logs + Sentry) and left unstamped, so the rake task can
  # retry it.
  module SignupStatusEmails
    KINDS = [:approved, :pending, :denied].freeze

    module_function

    def enabled?
      AppConfigHelper.get_app_config(AppConfig::SIGNUP_STATUS_EMAILS) == "1"
    end

    # Live hooks. Each is a no-op while the switch is off.
    def pending(signup)
      return false unless enabled?

      deliver(:pending, signup.account_email, [signup], :status_email_sent_at)
    end

    def denied(denied_signup)
      return false unless enabled?

      deliver(:denied, denied_signup.account_email, [denied_signup], :status_email_sent_at)
    end

    def approved(user)
      return false unless enabled?

      deliver(:approved, user.email, [user], :signup_approved_email_sent_at)
    end

    # Send one email and stamp every record it covers. Returns true when sent (or already sent), false when
    # skipped or failed. Ignores the switch: the rake task calls this directly.
    def deliver(kind, email, records, column)
      records = Array(records).compact
      return true if records.present? && records.all? { |r| r.public_send(column).present? }

      email = email.to_s.strip
      return false if email.blank?

      SignupStatusMailer.public_send(kind, email).deliver_now!
      now = Time.current
      # update_columns: a pure audit stamp, no validations/callbacks (an encrypted-field or model
      # validation problem must not turn a delivered email into a re-send).
      records.each { |r| r.update_columns(column => now) } # rubocop:disable Rails/SkipsModelValidations
      Rails.logger.info("[SignupStatusEmails] sent #{kind} (#{records.size} record(s))")
      true
    rescue StandardError => e
      ExportControl::ScreeningAudit.report_failure("signup.status_email_failed", error: e, kind: kind.to_s)
      false
    end

    # --- held-email backlog (rake signup_status_emails:*) -----------------------------------------------

    # PendingSignup rows still under review and not yet told. One email per address: an applicant who
    # submitted twice has two rows; both are stamped by the single send.
    def pending_backlog
      group_by_email(PendingSignup.pending.where(status_email_sent_at: nil).order(:id).to_a)
    end

    # Officer denials not yet told. Auto (legacy sanctioned-jurisdiction) denials are excluded: an officer
    # can still reverse them, and they were never adjudicated, so the "compliance review" email is wrong.
    def denied_backlog
      rows = DeniedSignup.not_reinstated
                         .where(decided_by: DeniedSignup::DECIDED_BY_OFFICER, status_email_sent_at: nil)
                         .order(:id).to_a
      group_by_email(rows)
    end

    # Accounts CREATED by screening (ProvisionScreenedAccountJob: cleared, no created_by_user_id) on/after
    # `since` that were not sent the approved email. An existing account that re-applied is excluded: it was
    # never re-created and already got the existing-account email. `since` is REQUIRED so a run never emails
    # every account that ever existed.
    def approved_backlog(since:)
      raise ArgumentError, "since is required" if since.blank?

      users = User.where(signup_approved_email_sent_at: nil, created_by_user_id: nil)
                  .where.not(export_control_cleared_at: nil)
                  .where("users.created_at >= ?", since)
                  .order(:id).to_a
      users.map { |u| [u.email.to_s.downcase, [u]] }
    end

    def backlog(kind, since: nil)
      case kind.to_sym
      when :pending then pending_backlog
      when :denied then denied_backlog
      when :approved then approved_backlog(since: since)
      else raise ArgumentError, "unknown kind #{kind.inspect} (expected one of #{KINDS.join(', ')})"
      end
    end

    def column_for(kind)
      kind.to_sym == :approved ? :signup_approved_email_sent_at : :status_email_sent_at
    end

    # Send the backlog for one kind. apply: false only counts. Returns {eligible:, sent:, failed:}.
    # A denial that has a still-pending row for the same address is never sent twice in one run because
    # each kind is its own run and stamps its own records.
    def send_held(kind, since: nil, apply: false, limit: nil)
      groups = backlog(kind, since: since)
      groups = groups.first(limit.to_i) if limit.present?
      result = { eligible: groups.size, sent: 0, failed: 0 }
      return result unless apply

      column = column_for(kind)
      groups.each do |email, records|
        if deliver(kind.to_sym, email, records, column)
          result[:sent] += 1
        else
          result[:failed] += 1
        end
      end
      result
    end

    def group_by_email(rows)
      rows.select { |r| r.account_email.present? }
          .group_by { |r| r.account_email.to_s.strip.downcase }
          .to_a
    end
  end
end
