require 'rails_helper'

# The applicant status emails carry the program-approved wording verbatim and no screening detail.
RSpec.describe SignupStatusMailer, type: :mailer do
  {
    approved: ["SeqtoID Access Approved", "Your account has been approved."],
    pending: ["SeqtoID Access Request Received", "Please do not create additional accounts"],
    denied: ["SeqtoID Access Request Denied", "cannot be changed through a ServiceNow support request"],
  }.each do |kind, (subject, phrase)|
    it "builds the #{kind} email" do
      mail = described_class.public_send(kind, "applicant@ucsf.edu")
      expect(mail.to).to eq(["applicant@ucsf.edu"])
      expect(mail.subject).to eq(subject)
      expect(mail.text_part.body.to_s).to include(phrase)
      expect(mail.html_part.body.to_s).to include(phrase)
    end
  end
end
