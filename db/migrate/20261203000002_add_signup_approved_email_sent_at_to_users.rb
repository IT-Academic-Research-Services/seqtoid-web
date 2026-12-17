# When a screened applicant was sent the "SeqtoID Access Approved" email. NULL = not sent (including every
# account created before this column existed); the held-email rake task only considers accounts cleared
# on or after an explicit SINCE date, so old accounts are never emailed by accident.
class AddSignupApprovedEmailSentAtToUsers < ActiveRecord::Migration[7.2]
  def change
    add_column :users, :signup_approved_email_sent_at, :datetime, if_not_exists: true
  end
end
