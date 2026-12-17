# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProvisionScreenedAccountJob do
  let(:account) { { 'email' => 'Jane@UCSF.edu', 'name' => 'Jane Doe' } }

  describe 'approved' do
    let(:payload) { { 'decision' => 'approved', 'correlation_id' => 'User:1', 'account' => account } }

    it 'provisions a new account (DB + Auth0 + activation) via UserFactoryService' do
      allow(User).to receive(:find_by).with(email: 'jane@ucsf.edu').and_return(nil)
      factory = instance_double(UserFactoryService)
      expect(UserFactoryService).to receive(:new)
        .with(email: 'jane@ucsf.edu', name: 'Jane Doe', institution: nil,
              role: User::ROLE_REGULAR_USER, send_activation: true,
              export_control_cleared_at: an_instance_of(ActiveSupport::TimeWithZone)).and_return(factory)
      expect(factory).to receive(:call)

      described_class.new.run(payload)
    end

    it 'sends the approved status email for the new account only' do
      allow(User).to receive(:find_by).and_return(nil)
      user = build_stubbed(:user, email: 'jane@ucsf.edu')
      allow(UserFactoryService).to receive(:new).and_return(instance_double(UserFactoryService, call: user))
      expect(ExportControl::SignupStatusEmails).to receive(:approved).with(user)

      described_class.new.run(payload)
    end

    it 'does not send the approved status email when the account already existed' do
      existing = build_stubbed(:user, email: 'jane@ucsf.edu', export_control_cleared_at: 1.day.ago)
      allow(User).to receive(:find_by).with(email: 'jane@ucsf.edu').and_return(existing)
      expect(ExportControl::SignupStatusEmails).not_to receive(:approved)

      described_class.new.run(payload)
    end

    it 'saves the institution from the signup form on the new account' do
      allow(User).to receive(:find_by).and_return(nil)
      factory = instance_double(UserFactoryService, call: nil)
      expect(UserFactoryService).to receive(:new)
        .with(hash_including(institution: 'University of California, San Francisco')).and_return(factory)

      described_class.new.run(payload.merge(
                                'account' => account.merge('institution' => '  University of California, San Francisco  ')
                              ))
    end

    it 'truncates an institution longer than the users column instead of failing the insert' do
      allow(User).to receive(:find_by).and_return(nil)
      factory = instance_double(UserFactoryService, call: nil)
      long_name = 'X' * 180
      expect(UserFactoryService).to receive(:new)
        .with(hash_including(institution: 'X' * ProvisionScreenedAccountJob::USER_INSTITUTION_MAX_LENGTH))
        .and_return(factory)

      described_class.new.run(payload.merge('account' => account.merge('institution' => long_name)))
    end

    # A cleared applicant whose typed name fails the User name validation (periods, digits, parentheses,
    # letters outside Latin-1) used to be turned into a silent denial. The name is normalized instead.
    {
      "Dr. Jane O'Neil" => "Dr Jane O'Neil",
      'José Núñez' => 'José Núñez',
      'Li 2' => 'Li',
      '(Ann)' => 'Ann',
      'Łukasz  Wałęsa' => 'Lukasz Walesa',
      'Smith, J.R.' => 'Smith J R',
    }.each do |typed, expected|
      it "normalizes the name #{typed.inspect} to #{expected.inspect} so the account is created" do
        allow(User).to receive(:find_by).and_return(nil)
        factory = instance_double(UserFactoryService, call: nil)
        expect(UserFactoryService).to receive(:new).with(hash_including(name: expected)).and_return(factory)
        expect(User.new(name: expected).tap(&:validate).errors[:name]).to be_empty

        described_class.new.run(payload.merge('account' => account.merge('name' => typed)))
      end
    end

    it 'falls back to the email local-part when nothing usable is left of the name' do
      allow(User).to receive(:find_by).and_return(nil)
      factory = instance_double(UserFactoryService, call: nil)
      expect(UserFactoryService).to receive(:new).with(hash_including(name: 'jane')).and_return(factory)

      described_class.new.run(payload.merge('account' => account.merge('name' => '123 (#)')))
    end

    it 'creates a real account for a name with a period (no denial)' do
      allow(Auth0UserManagementHelper).to receive(:create_auth0_user).and_return({ 'user_id' => 'auth0|x' })
      allow_any_instance_of(UserFactoryService).to receive(:send_activation_email)
      allow_any_instance_of(UserFactoryService).to receive(:record_new_user_in_airtable)
      expect_any_instance_of(described_class).not_to receive(:deny)

      described_class.new.run(payload.merge('account' => account.merge('name' => 'Dr. Jane Doe')))

      expect(User.find_by(email: 'jane@ucsf.edu')&.name).to eq('Dr Jane Doe')
    end

    it 'marks an existing account cleared instead of creating another one' do
      user = create(:user, email: 'jane@ucsf.edu')
      expect(user.export_control_cleared_at).to be_nil
      expect(UserFactoryService).not_to receive(:new)

      described_class.new.run(payload)

      expect(user.reload.export_control_cleared_at).to be_present
    end

    it 'is idempotent: a replayed callback keeps the first clearance time' do
      first = Time.zone.parse('2026-10-08 19:55:47')
      user = create(:user, email: 'jane@ucsf.edu', export_control_cleared_at: first)
      expect(UserFactoryService).not_to receive(:new)

      described_class.new.run(payload)

      expect(user.reload.export_control_cleared_at).to eq(first)
    end

    it 'does nothing when the account email is blank' do
      expect(UserFactoryService).not_to receive(:new)
      described_class.new.run('decision' => 'approved', 'account' => { 'name' => 'No Email' })
    end
  end

  describe 'denied' do
    let(:payload) { { 'decision' => 'denied', 'correlation_id' => 'User:1', 'account' => account } }

    context 'by default (denied applicants are sent nothing)' do
      it 'sends no email' do
        expect(UserMailer).not_to receive(:account_creation_denied)

        expect { described_class.new.run(payload) }.not_to raise_error
      end
    end

    context 'when the denial email is switched on' do
      before { AppConfig.create!(key: AppConfig::SEND_SIGNUP_DENIAL_EMAIL, value: '1') }

      it 'sends the "unable to accept" email' do
        mail = double('mail')
        expect(UserMailer).to receive(:account_creation_denied).with('Jane@UCSF.edu').and_return(mail)
        expect(mail).to receive(:deliver_now!)

        described_class.new.run(payload)
      end

      it 'alerts and raises when the email cannot be sent, instead of losing it silently' do
        mail = double('mail')
        allow(UserMailer).to receive(:account_creation_denied).and_return(mail)
        allow(mail).to receive(:deliver_now!).and_raise(StandardError, 'MessageRejected')
        expect(ExportControl::ScreeningAudit).to receive(:report_failure)
          .with('signup.denial_email_failed', hash_including(:error))

        expect { described_class.new.run(payload) }.to raise_error(StandardError, 'MessageRejected')
      end
    end
  end

  it 'ignores an unknown decision (never provisions)' do
    expect(UserFactoryService).not_to receive(:new)
    described_class.new.run('decision' => 'weird', 'account' => account)
  end

  # SMP-1901 -- the CZ ID transfer request captured pre-account on the signup form is copied onto the user
  # here (the only point at which the user exists) and the sidecar row is then removed.
  describe 'CZ ID transfer request' do
    let(:approved) { { 'decision' => 'approved', 'correlation_id' => 'Signup:x', 'account' => account } }

    def stub_provisioned_user(user)
      allow(User).to receive(:find_by).with(email: 'jane@ucsf.edu').and_return(nil)
      factory = instance_double(UserFactoryService)
      allow(factory).to receive(:call).and_return(user)
      allow(UserFactoryService).to receive(:new).and_return(factory)
    end

    it 'copies a matching request onto the provisioned user and deletes the row' do
      user = create(:user, email: 'jane@ucsf.edu')
      CzidTransferRequest.create!(email: 'jane@ucsf.edu', wants_czid_data_transferred: true,
                                  czid_account_email: 'jane@czid.org')
      stub_provisioned_user(user)

      described_class.new.run(approved)

      expect(user.reload.wants_czid_data_transferred).to be(true)
      expect(user.czid_account_email).to eq('jane@czid.org')
      expect(CzidTransferRequest.find_by(email: 'jane@ucsf.edu')).to be_nil
    end

    it 'provisions fine when there is no matching request (columns stay at defaults)' do
      user = create(:user, email: 'jane@ucsf.edu')
      stub_provisioned_user(user)

      expect { described_class.new.run(approved) }.not_to raise_error
      expect(user.reload.wants_czid_data_transferred).to be(false)
      expect(user.czid_account_email).to be_nil
    end

    it 'KEEPS the stored request when the applicant is denied (a denial can be reversed; the record stays)' do
      CzidTransferRequest.create!(email: 'jane@ucsf.edu', wants_czid_data_transferred: true,
                                  czid_account_email: 'jane@czid.org')

      described_class.new.run('decision' => 'denied', 'correlation_id' => 'Signup:x', 'account' => account)

      expect(CzidTransferRequest.find_by(email: 'jane@ucsf.edu')).to be_present
    end
  end

  # SMP-1902 -- backstop: if provisioning hits a User validation error (e.g. a blocked email domain that
  # slipped past the signup-form check), the job must take the DENY path rather than raise and leave the
  # applicant in limbo. (Whether that sends an email is governed by SEND_SIGNUP_DENIAL_EMAIL, off by default.)
  describe 'a validation error at provisioning' do
    let(:approved) do
      { 'decision' => 'approved', 'correlation_id' => 'Signup:x',
        'account' => { 'email' => 'blocked@gmail.com', 'name' => 'Blocked User' }, }
    end

    it 'denies instead of raising' do
      allow(User).to receive(:find_by).with(email: 'blocked@gmail.com').and_return(nil)
      invalid = User.new(email: 'blocked@gmail.com')
      invalid.errors.add(:email, 'cannot be a personal or temporary email address')
      factory = instance_double(UserFactoryService)
      allow(factory).to receive(:call).and_raise(ActiveRecord::RecordInvalid.new(invalid))
      allow(UserFactoryService).to receive(:new).and_return(factory)

      expect_any_instance_of(described_class).to receive(:deny).and_call_original
      expect(UserMailer).not_to receive(:account_creation_denied)
      expect(ExportControl::ScreeningAudit).to receive(:report_failure)
        .with('signup.provision_invalid', hash_including(correlation_id: 'Signup:x', invalid_attributes: 'email'))

      expect { described_class.new.run(approved) }.not_to raise_error
    end
  end
end
