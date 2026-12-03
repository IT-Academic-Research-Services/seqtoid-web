# Applicant status emails (approved / pending / denied). Each screening table records when its applicant
# was sent the matching status email. NULL means "not sent yet": while the emails are switched off (the
# SES cutover), rows stay NULL and are sent later by `rake signup_status_emails:send_held`.
class AddStatusEmailSentAtToSignups < ActiveRecord::Migration[7.2]
  def change
    add_column :pending_signups, :status_email_sent_at, :datetime, if_not_exists: true
    add_column :denied_signups, :status_email_sent_at, :datetime, if_not_exists: true
  end
end
