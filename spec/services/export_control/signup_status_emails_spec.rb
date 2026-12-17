require 'rails_helper'

# Applicant status emails: the on/off switch, send-once stamping, failure handling (never raises, stays
# retryable) and the held-email backlog the rake task sends after the SES cutover.
RSpec.describe ExportControl::SignupStatusEmails do
  def switch(value)
    allow(AppConfigHelper).to receive(:get_app_config).and_call_original
    allow(AppConfigHelper).to receive(:get_app_config).with(AppConfig::SIGNUP_STATUS_EMAILS).and_return(value)
  end

  before { ActionMailer::Base.deliveries.clear }

  describe 'live hooks' do
    let(:signup) { create(:pending_signup, account_email: "held@ucsf.edu") }

    it 'sends nothing and stamps nothing while the switch is off (held for later)' do
      switch(nil)
      expect(described_class.pending(signup)).to be(false)
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(signup.reload.status_email_sent_at).to be_nil
    end

    it 'sends the pending email once and stamps the signup when on' do
      switch("1")
      expect(described_class.pending(signup)).to be(true)
      expect(described_class.pending(signup.reload)).to be(true)
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      mail = ActionMailer::Base.deliveries.first
      expect(mail.to).to eq(["held@ucsf.edu"])
      expect(mail.subject).to eq("SeqtoID Access Request Received")
      expect(signup.reload.status_email_sent_at).to be_present
    end

    it 'sends the denied email for a denial' do
      switch("1")
      denied = create(:denied_signup, decided_by: DeniedSignup::DECIDED_BY_OFFICER, account_email: "no@x.org")
      described_class.denied(denied)
      expect(ActionMailer::Base.deliveries.last.subject).to eq("SeqtoID Access Request Denied")
      expect(denied.reload.status_email_sent_at).to be_present
    end

    it 'sends the approved email for a new account' do
      switch("1")
      user = create(:user, email: "new@ucsf.edu")
      described_class.approved(user)
      expect(ActionMailer::Base.deliveries.last.subject).to eq("SeqtoID Access Approved")
      expect(user.reload.signup_approved_email_sent_at).to be_present
    end

    it 'never raises on a mail failure, reports it, and leaves the record unstamped for a retry' do
      switch("1")
      allow(SignupStatusMailer).to receive(:pending).and_raise(StandardError, "ses down")
      expect(ExportControl::ScreeningAudit).to receive(:report_failure)
        .with("signup.status_email_failed", hash_including(kind: "pending"))
      expect(described_class.pending(signup)).to be(false)
      expect(signup.reload.status_email_sent_at).to be_nil
    end
  end

  describe '.send_held' do
    before { switch(nil) }

    it 'sends one pending email per address, stamps every row, and skips resolved or already-sent rows' do
      a1 = create(:pending_signup, account_email: "a@ucsf.edu")
      a2 = create(:pending_signup, account_email: "A@ucsf.edu")
      create(:pending_signup, :resolved, account_email: "done@ucsf.edu")
      create(:pending_signup, account_email: "told@ucsf.edu", status_email_sent_at: 1.day.ago)

      dry = described_class.send_held(:pending)
      expect(dry).to eq(eligible: 1, sent: 0, failed: 0)
      expect(ActionMailer::Base.deliveries).to be_empty

      expect(described_class.send_held(:pending, apply: true)).to eq(eligible: 1, sent: 1, failed: 0)
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      expect([a1, a2].map { |r| r.reload.status_email_sent_at }).to all(be_present)

      expect(described_class.send_held(:pending, apply: true)).to eq(eligible: 0, sent: 0, failed: 0)
    end

    it 'sends denials only for officer decisions that were not reinstated' do
      create(:denied_signup, decided_by: DeniedSignup::DECIDED_BY_OFFICER, account_email: "o@x.org")
      create(:denied_signup) # auto (legacy sanctioned-jurisdiction) denial
      create(:denied_signup, decided_by: DeniedSignup::DECIDED_BY_OFFICER, reinstated_at: Time.current)
      expect(described_class.send_held(:denied, apply: true)).to eq(eligible: 1, sent: 1, failed: 0)
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([["o@x.org"]])
    end

    it 'requires SINCE for approved and only picks accounts screening created since then' do
      expect { described_class.send_held(:approved) }.to raise_error(ArgumentError)
      admin = create(:user)
      recent = create(:user, email: "recent@ucsf.edu", export_control_cleared_at: Time.current)
      create(:user, export_control_cleared_at: Time.current, created_at: 30.days.ago)
      create(:user, export_control_cleared_at: Time.current, created_by_user_id: admin.id)
      create(:user) # not cleared

      result = described_class.send_held(:approved, since: 2.days.ago, apply: true)
      expect(result).to eq(eligible: 1, sent: 1, failed: 0)
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([["recent@ucsf.edu"]])
      expect(recent.reload.signup_approved_email_sent_at).to be_present
    end

    it 'honours LIMIT for a canary run' do
      3.times { |i| create(:pending_signup, account_email: "p#{i}@ucsf.edu") }
      expect(described_class.send_held(:pending, apply: true, limit: 2)).to eq(eligible: 2, sent: 2, failed: 0)
    end
  end
end
