# frozen_string_literal: true

# Send the applicant status emails that were HELD while AppConfig::SIGNUP_STATUS_EMAILS was off (the SES
# cutover). Dry run unless APPLY=1: a dry run prints only counts, never addresses.
#
# Where to run each kind (the data lives in different databases):
#   pending, denied -> the SCREENING WORKER pod (isolated screening database)
#   approved        -> a WEB pod (app database); SINCE is required
#
#   rake signup_status_emails:backlog                       # counts for the kinds this pod can see
#   rake signup_status_emails:send_held KIND=pending
#   rake signup_status_emails:send_held KIND=pending APPLY=1
#   rake signup_status_emails:send_held KIND=denied APPLY=1
#   rake signup_status_emails:send_held KIND=approved SINCE=2026-11-19 APPLY=1
#   LIMIT=5 sends only the first 5 addresses (a canary before the full run).
#
# Re-running is safe: every sent email is stamped and never sent again. Failures are reported and stay
# unstamped, so the next run retries them. After the backlog is sent, set the app config
# signup_status_emails=1 so new decisions are emailed live.
namespace :signup_status_emails do
  desc 'Count held applicant status emails (pending/denied need the screening worker; approved needs SINCE)'
  task backlog: :environment do
    emails = ExportControl::SignupStatusEmails
    puts "switch signup_status_emails: #{emails.enabled? ? 'ON (live sends)' : 'OFF (held)'}"
    [:pending, :denied].each do |kind|
      groups = emails.backlog(kind)
      puts "#{kind}: #{groups.size} address(es), #{groups.sum { |_, rows| rows.size }} record(s)"
    rescue StandardError => e
      puts "#{kind}: unavailable here (#{e.class})"
    end
    if ENV['SINCE'].present?
      puts "approved since #{ENV['SINCE']}: #{emails.backlog(:approved, since: Time.zone.parse(ENV['SINCE'])).size} account(s)"
    else
      puts "approved: pass SINCE=YYYY-MM-DD to count"
    end
  end

  desc 'Send held applicant status emails for one KIND (dry run unless APPLY=1)'
  task send_held: :environment do
    kind = ENV['KIND'].to_s
    abort("KIND must be one of: #{ExportControl::SignupStatusEmails::KINDS.join(', ')}") unless
      ExportControl::SignupStatusEmails::KINDS.map(&:to_s).include?(kind)
    since = ENV['SINCE'].present? ? Time.zone.parse(ENV['SINCE']) : nil
    abort('KIND=approved needs SINCE=YYYY-MM-DD') if kind == 'approved' && since.nil?
    apply = ENV['APPLY'] == '1'

    result = ExportControl::SignupStatusEmails.send_held(kind, since: since, apply: apply, limit: ENV['LIMIT'])
    mode = apply ? 'SENT' : 'DRY RUN'
    puts "#{mode} #{kind}: eligible=#{result[:eligible]} sent=#{result[:sent]} failed=#{result[:failed]}"
    abort('Some sends failed; see the logs / Sentry (signup.status_email_failed), then re-run') if result[:failed].positive?
  end
end
