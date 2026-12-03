require 'rails_helper'

RSpec::Matchers.define_negated_matcher :not_change, :change

# CZID-598 -- the Descartes Incident Manager resolution poller. Proves, with a stubbed ResolutionClient
# (no live SOAP), the verdict -> release/keep-held mapping across the full IM lifecycle, correlation by
# sdistributedid / soptionalid, idempotent re-processing, the OFF-by-default self-skip (no network, no
# writes), the inert-when-unconfigured skip, and the fail-closed "never advance the watermark on error".
RSpec.describe ResolveScreeningHolds, type: :job do
  let(:client) { instance_double(ExportControl::Descartes::ResolutionClient, configured?: true) }

  # A held subject: a hit screening_result (On Hold-RPS) with a known sdistributedid + a matching active
  # hold. sdistributedid is the primary correlation key back from the poll.
  def held_subject(sdistributedid:, soptionalid: '0', subject_ref: nil)
    ref = subject_ref || "user:#{sdistributedid}"
    sr = create(:screening_result, :red, subject_ref: ref, soptionalid: soptionalid,
                                         sdistributedid: sdistributedid)
    hold = create(:hold, subject_ref: ref, screening_result: sr)
    [sr, hold]
  end

  def verdict(status:, shresult_id: nil, shoptid: '')
    ExportControl::Descartes::ResolutionClient::Verdict.new(
      shresult_id: shresult_id, shstatus: status, shoptid: shoptid, shrevdate: '07-24-2018 17:39:06'
    )
  end

  def enable!
    AppConfigHelper.set_app_config(AppConfig::ENABLE_DESCARTES_SCREENING, '1')
  end

  # Run the job with a stubbed client that returns the given verdicts.
  def run_with(verdicts)
    job = described_class.new
    allow(job).to receive(:client).and_return(client)
    allow(client).to receive(:poll).and_return(verdicts)
    job.run
    job
  end

  before { HttpResilience.reset! }

  describe '.disposition_for -- the IM lifecycle mapping (fail-closed)' do
    it 'releases only on the terminal-clear states' do
      ['Cleared', 'False Hit', 'CRI Auto-Clear'].each do |s|
        expect(described_class.disposition_for(s)).to eq(:release)
      end
    end

    it 'denies (keep held) on True Hit' do
      expect(described_class.disposition_for('True Hit')).to eq(:deny)
    end

    it 'keeps held on every non-terminal or unknown status' do
      ['DS New', 'Actioned', 'Escalated', 'Closed', 'something weird', '', nil].each do |s|
        expect(described_class.disposition_for(s)).to eq(:keep_held)
      end
    end
  end

  describe '#run -- verdict application' do
    before { enable! }

    it 'RELEASES the hold on Cleared and stamps the incident id' do
      sr, hold = held_subject(sdistributedid: '100')
      run_with([verdict(status: 'Cleared', shresult_id: '100')])

      expect(hold.reload).not_to be_active
      expect(sr.reload.incident_id).to eq('100')
    end

    it 'records the release adjudication durably on the hold (SMP-1253)' do
      _sr, hold = held_subject(sdistributedid: '100b')
      run_with([verdict(status: 'Cleared', shresult_id: '100b')])

      hold.reload
      expect(hold.disposition).to eq(Hold::DISPOSITION_RELEASED)
      expect(hold.resolution_status).to eq('Cleared')
      expect(hold.incident_id).to eq('100b')
      expect(hold.resolved_at).to be_present
    end

    it 'RELEASES on False Hit' do
      _sr, hold = held_subject(sdistributedid: '101')
      run_with([verdict(status: 'False Hit', shresult_id: '101')])
      expect(hold.reload).not_to be_active
    end

    it 'RELEASES on CRI Auto-Clear' do
      _sr, hold = held_subject(sdistributedid: '102')
      run_with([verdict(status: 'CRI Auto-Clear', shresult_id: '102')])
      expect(hold.reload).not_to be_active
    end

    it 'KEEPS HELD on True Hit (terminal deny) and still records the incident' do
      sr, hold = held_subject(sdistributedid: '103')
      run_with([verdict(status: 'True Hit', shresult_id: '103')])

      expect(hold.reload).to be_active
      expect(sr.reload.incident_id).to eq('103')
    end

    it 'records the True Hit deny durably on the hold while leaving it in force (SMP-1253)' do
      _sr, hold = held_subject(sdistributedid: '103b')
      run_with([verdict(status: 'True Hit', shresult_id: '103b')])

      hold.reload
      expect(hold).to be_active # a deny never releases the hold
      expect(hold).to be_adjudicated # but the review is now durable, not just logged
      expect(hold.disposition).to eq(Hold::DISPOSITION_DENIED)
      expect(hold.resolution_status).to eq('True Hit')
      expect(hold.incident_id).to eq('103b')
      expect(hold.resolved_at).to be_present
    end

    ['DS New', 'Actioned', 'Escalated', 'Closed'].each do |status|
      it "KEEPS HELD on the non-terminal status #{status}" do
        _sr, hold = held_subject(sdistributedid: "200-#{status}")
        run_with([verdict(status: status, shresult_id: "200-#{status}")])
        expect(hold.reload).to be_active
      end
    end

    it 'correlates by soptionalid (table-keyed) when the result id does not match a row' do
      sr = create(:screening_result, :red, subject_ref: 'user:sopt', soptionalid: '4242',
                                           sdistributedid: 'unmatched-dist')
      hold = create(:hold, subject_ref: 'user:sopt', screening_result: sr)

      run_with([verdict(status: 'Cleared', shresult_id: 'no-such-dist', shoptid: '4242')])
      expect(hold.reload).not_to be_active
    end

    it 'via the soptionalid fallback, releases only the most-recent held screen, not unrelated older ones (SMP-1694)' do
      # One user (same table-keyed soptionalid) with TWO distinct screens, each with its own active hold.
      old_sr = create(:screening_result, :red, subject_ref: 'user:multi', soptionalid: '7777',
                                               sdistributedid: 'old-dist', screened_at: 3.days.ago)
      old_hold = create(:hold, subject_ref: 'user:multi', screening_result: old_sr)

      new_sr = create(:screening_result, :red, subject_ref: 'user:multi', soptionalid: '7777',
                                               sdistributedid: 'new-dist', screened_at: 1.hour.ago)
      new_hold = create(:hold, subject_ref: 'user:multi', screening_result: new_sr)

      # A verdict whose result id matches no row -> forced down the soptionalid fallback path.
      run_with([verdict(status: 'Cleared', shresult_id: 'no-such-dist', shoptid: '7777')])

      expect(new_hold.reload).not_to be_active # the single most-recent held screen is released
      expect(old_hold.reload).to be_active     # the unrelated older screen's hold is left in force
    end

    it 'NEVER correlates on the ambiguous soptionalid "0"' do
      _sr, hold = held_subject(sdistributedid: 'zzz', soptionalid: '0')
      # verdict carries no matching result id and only the ambiguous "0" optid -> no correlation, no-op.
      run_with([verdict(status: 'Cleared', shresult_id: 'other', shoptid: '0')])
      expect(hold.reload).to be_active
    end
  end

  describe '#run -- idempotency (re-processing a verdict is a no-op)' do
    before { enable! }

    it 're-applies the same Cleared verdict without error and keeps the first release timestamp' do
      _sr, hold = held_subject(sdistributedid: '300')
      run_with([verdict(status: 'Cleared', shresult_id: '300')])
      first_released_at = hold.reload.released_at
      expect(first_released_at).to be_present

      run_with([verdict(status: 'Cleared', shresult_id: '300')])
      expect(hold.reload.released_at).to eq(first_released_at)
    end
  end

  describe '#run -- watermark cursor' do
    before { enable! }

    it 'advances the cursor to the window "To" on a successful poll' do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 7, 9, 12, 0, 0))
      run_with([])
      cursor = AppConfigHelper.get_app_config(AppConfig::DESCARTES_RESOLUTION_POLL_CURSOR)
      expect(cursor).to eq('2026-07-09T12:00:00')
    end

    it 'polls from the persisted cursor as the From bound' do
      AppConfigHelper.set_app_config(AppConfig::DESCARTES_RESOLUTION_POLL_CURSOR, '2026-07-09T00:00:00')
      job = described_class.new
      allow(job).to receive(:client).and_return(client)
      expect(client).to receive(:poll)
        .with(hash_including(time_from: Time.parse('2026-07-09T00:00:00Z').utc))
        .and_return([])
      job.run
    end

    it 'does NOT advance the cursor when the poll raises (fail-closed re-poll)' do
      AppConfigHelper.set_app_config(AppConfig::DESCARTES_RESOLUTION_POLL_CURSOR, '2026-07-09T00:00:00')
      job = described_class.new
      allow(job).to receive(:client).and_return(client)
      allow(client).to receive(:poll).and_raise(ExportControl::Descartes::ResolutionClient::Error, 'boom')

      expect { job.run }.to raise_error(ExportControl::Descartes::ResolutionClient::Error)
      expect(AppConfigHelper.get_app_config(AppConfig::DESCARTES_RESOLUTION_POLL_CURSOR))
        .to eq('2026-07-09T00:00:00')
    end

    it 'does NOT release a hold when the poll raises' do
      _sr, hold = held_subject(sdistributedid: '400')
      job = described_class.new
      allow(job).to receive(:client).and_return(client)
      allow(client).to receive(:poll).and_raise(ExportControl::Descartes::ResolutionClient::Error, 'boom')
      expect { job.run }.to raise_error(StandardError)
      expect(hold.reload).to be_active
    end

    # SMP-1693 (gap C-125): LogUtil.log_error uses the exception message as the Sentry event title AND
    # the job re-raises so it also lands in the Resque failure record. Because the client now raises with
    # the vendor MARKER only, neither observability signal carries a screened party's name.
    it 'reports a marker-only error to Sentry/Resque without any party name' do
      job = described_class.new
      allow(job).to receive(:client).and_return(client)
      allow(client).to receive(:poll)
        .and_raise(ExportControl::Descartes::ResolutionClient::Error,
                   'IMTimeStampSearch job error: ERROR: Access to RPS Denied.')
      allow(LogUtil).to receive(:log_error).and_call_original

      expect { job.run }.to raise_error(ExportControl::Descartes::ResolutionClient::Error) { |e|
        # The re-raised message (-> Resque failure record) and its use as the Sentry title carry no PII.
        expect(e.message).not_to match(/Wayne|SHname|SHcompany/)
      }
      expect(LogUtil).to have_received(:log_error)
        .with(a_string_matching(/poll failed; holds left in force/),
              hash_including(exception: kind_of(ExportControl::Descartes::ResolutionClient::Error)))
    end
  end

  describe '#run -- error-hold retry' do
    it 're-screens errored signups (ScreeningRetry) on every enabled run' do
      enable!
      expect(ExportControl::ScreeningRetry).to receive(:run)
      run_with([])
    end

    it 'does not retry when the flag is OFF' do
      expect(ExportControl::ScreeningRetry).not_to receive(:run)
      described_class.new.run
    end
  end

  describe '#run -- OFF-by-default self-skip (full no-op)' do
    it 'when the flag is OFF: polls NOTHING, writes NOTHING, does not build a client' do
      # Flag defaults off; do not set it.
      _sr, hold = held_subject(sdistributedid: '500')

      job = described_class.new
      # If the client were built/polled, this spy would receive :poll -- assert it never does.
      expect(job).not_to receive(:client)

      expect { job.run }.to(not_change { hold.reload.released_at })
      expect(hold.reload).to be_active
    end

    it 'when the flag is OFF: .perform is a clean no-op' do
      expect { described_class.perform }.not_to raise_error
    end
  end

  describe '#run -- inert when unconfigured (flag on, no creds)' do
    it 'skips when the ResolutionClient is not configured -- no poll' do
      enable!
      unconfigured = instance_double(ExportControl::Descartes::ResolutionClient, configured?: false)
      job = described_class.new
      allow(job).to receive(:client).and_return(unconfigured)
      expect(unconfigured).not_to receive(:poll)
      expect { job.run }.not_to raise_error
    end
  end

  # Piece 5b -- when a hold resolves, drive the account-provisioning callback to the web app from the
  # PendingSignup held for that subject. (Option A standalone-service model.)
  describe '#run -- driving the account-provisioning callback on resolution' do
    before { enable! }

    it 'posts an APPROVED callback (with the held account) and resolves the signup when a hold is released' do
      held_subject(sdistributedid: '900001', subject_ref: 'User:900')
      create(:pending_signup, subject_ref: 'User:900', screening_id: 'scr-900',
                              callback_url: 'http://web/internal/v1/screening_result')
      captured = nil
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed) { |_u, body| captured = JSON.parse(body) }

      run_with([verdict(status: 'Cleared', shresult_id: '900001')])

      expect(captured['decision']).to eq('approved')
      expect(captured['path']).to eq('manual')
      expect(captured['correlation_id']).to eq('User:900')
      expect(captured['account']['email']).to eq('applicant@ucsf.edu')
      expect(PendingSignup.pending_for('User:900')).to be_nil # resolved
    end

    it 'posts a DENIED callback carrying the account on a True Hit (so the applicant can be emailed)' do
      held_subject(sdistributedid: '900002', subject_ref: 'User:901')
      create(:pending_signup, subject_ref: 'User:901', callback_url: 'http://web/internal/v1/screening_result')
      captured = nil
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed) { |_u, body| captured = JSON.parse(body) }

      run_with([verdict(status: 'True Hit', shresult_id: '900002')])

      expect(captured['decision']).to eq('denied')
      # The held account is forwarded on denial too (full account_payload) so the callback receiver has a
      # recipient for UserMailer.account_creation_denied; deny reads only the email.
      expect(captured['account']['email']).to eq('applicant@ucsf.edu')
    end

    it 'hands the officer denial to the denied status email' do
      held_subject(sdistributedid: '900006', subject_ref: 'User:905')
      create(:pending_signup, subject_ref: 'User:905', callback_url: 'http://web/internal/v1/screening_result')
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed)
      expect(ExportControl::SignupStatusEmails).to receive(:denied)
        .with(having_attributes(subject_ref: 'User:905', decided_by: DeniedSignup::DECIDED_BY_OFFICER))

      run_with([verdict(status: 'True Hit', shresult_id: '900006')])
    end

    it 'MOVES the denied signup into denied_signups (kept as a compliance record, not left pending)' do
      sr, hold = held_subject(sdistributedid: '900005', subject_ref: 'User:904')
      create(:pending_signup, subject_ref: 'User:904', callback_url: 'http://web/internal/v1/screening_result')
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed)

      run_with([verdict(status: 'True Hit', shresult_id: '900005')])

      expect(PendingSignup.for_subject('User:904')).to be_empty
      denied = DeniedSignup.for_subject('User:904').sole
      expect(denied.decided_by).to eq(DeniedSignup::DECIDED_BY_OFFICER)
      expect(denied.resolution_status).to eq('True Hit')
      expect([denied.screening_result_id, denied.hold_id]).to eq([sr.id, hold.id])
      expect(denied.account_email).to eq('applicant@ucsf.edu')
    end

    it 'REINSTATES an auto-denied (sanctioned-jurisdiction) applicant when an officer clears the case' do
      sr = create(:screening_result, :red, subject_ref: 'Signup:auto1', sdistributedid: '920001')
      create(:hold, subject_ref: 'Signup:auto1', screening_result: sr, reason: Hold::REASON_SANCTIONED_JURISDICTION)
      denied = create(:denied_signup, subject_ref: 'Signup:auto1', screening_id: 'scr-auto1',
                                      account_email: 'cleared@example.org')
      captured = nil
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed) { |_u, body| captured = JSON.parse(body) }

      run_with([verdict(status: 'Cleared', shresult_id: '920001')])

      expect(captured['decision']).to eq('approved')
      expect(captured['correlation_id']).to eq('Signup:auto1')
      expect(captured['account']['email']).to eq('cleared@example.org')
      expect(denied.reload).to be_reinstated
      expect(denied.reinstated_by).to eq('officer:Cleared')
      expect(DeniedSignup.where(id: denied.id)).to exist # kept as history
    end

    it 'does not re-post a reinstatement on an overlapping re-poll of the same verdict' do
      sr = create(:screening_result, :red, subject_ref: 'Signup:auto2', sdistributedid: '920002')
      create(:hold, subject_ref: 'Signup:auto2', screening_result: sr, reason: Hold::REASON_SANCTIONED_JURISDICTION)
      create(:denied_signup, subject_ref: 'Signup:auto2')
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed)

      run_with([verdict(status: 'Cleared', shresult_id: '920002')])
      run_with([verdict(status: 'Cleared', shresult_id: '920002')])

      expect(ExportControl::ScreeningServiceClient).to have_received(:post_signed).once
    end

    it 'records an officer True Hit on an auto-denial without re-posting a denial' do
      sr = create(:screening_result, :red, subject_ref: 'Signup:auto3', sdistributedid: '920003')
      create(:hold, subject_ref: 'Signup:auto3', screening_result: sr, reason: Hold::REASON_SANCTIONED_JURISDICTION)
      denied = create(:denied_signup, subject_ref: 'Signup:auto3')
      expect(ExportControl::ScreeningServiceClient).not_to receive(:post_signed)

      run_with([verdict(status: 'True Hit', shresult_id: '920003')])

      expect(denied.reload.resolution_status).to eq('True Hit')
      expect(denied).not_to be_reinstated
    end

    it 'leaves the auto-denial un-reinstated when the approval callback fails (retried next poll)' do
      sr = create(:screening_result, :red, subject_ref: 'Signup:auto4', sdistributedid: '920004')
      create(:hold, subject_ref: 'Signup:auto4', screening_result: sr, reason: Hold::REASON_SANCTIONED_JURISDICTION)
      denied = create(:denied_signup, subject_ref: 'Signup:auto4')
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed).and_raise(StandardError.new('boom'))

      expect { run_with([verdict(status: 'Cleared', shresult_id: '920004')]) }.not_to raise_error
      expect(denied.reload).not_to be_reinstated
    end

    it 'ALERTS when an officer clears a signup that has no pending or archived record (applicant fell through)' do
      sr = create(:screening_result, :red, subject_ref: 'Signup:lost1', sdistributedid: '930001')
      create(:hold, subject_ref: 'Signup:lost1', screening_result: sr, reason: Hold::REASON_SANCTIONED_JURISDICTION)
      allow(ExportControl::ScreeningAudit).to receive(:report_failure)

      run_with([verdict(status: 'Cleared', shresult_id: '930001')])

      expect(ExportControl::ScreeningAudit).to have_received(:report_failure)
        .with('signup.verdict_unmatched', hash_including(subject_ref: 'Signup:lost1', decision: 'approved',
                                                         resolution_status: 'Cleared', incident_id: '930001'))
    end

    it 'stays quiet on a re-poll of an already-resolved signup verdict' do
      held_subject(sdistributedid: '930002', subject_ref: 'Signup:done1')
      create(:pending_signup, :resolved, subject_ref: 'Signup:done1')
      allow(ExportControl::ScreeningAudit).to receive(:report_failure)

      run_with([verdict(status: 'Cleared', shresult_id: '930002')])

      expect(ExportControl::ScreeningAudit).not_to have_received(:report_failure).with('signup.verdict_unmatched', anything)
    end

    it 'stays quiet for a non-signup (User:<id>) screen' do
      held_subject(sdistributedid: '930003', subject_ref: 'User:930003')
      allow(ExportControl::ScreeningAudit).to receive(:report_failure)

      run_with([verdict(status: 'Cleared', shresult_id: '930003')])

      expect(ExportControl::ScreeningAudit).not_to have_received(:report_failure).with('signup.verdict_unmatched', anything)
    end

    it 'does nothing when there is no held signup for the subject' do
      held_subject(sdistributedid: '900003', subject_ref: 'User:902')
      expect(ExportControl::ScreeningServiceClient).not_to receive(:post_signed)
      run_with([verdict(status: 'Cleared', shresult_id: '900003')])
    end

    it 'leaves the signup PENDING when the callback POST fails (retried next poll; never breaks resolution)' do
      _sr, hold = held_subject(sdistributedid: '900004', subject_ref: 'User:903')
      create(:pending_signup, subject_ref: 'User:903', callback_url: 'http://web/internal/v1/screening_result')
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed).and_raise(StandardError.new('boom'))

      expect { run_with([verdict(status: 'Cleared', shresult_id: '900004')]) }.not_to raise_error

      expect(PendingSignup.pending_for('User:903')).to be_present # still pending
      expect(hold.reload).not_to be_active # the hold itself still released (resolution not broken)
    end
  end

  # SAFETY NET (the second of the two resolution paths): when a compliance officer clears a previously
  # HELD screen, the poller RELEASES the hold and posts an approved callback to the same
  # /internal/v1/screening_result receiver that the sync auto-approve path uses. That receiver applies the
  # decision to the user's export-control CLEARANCE (ExportControl::ClearanceCallback). This proves the
  # end-to-end chain -- released hold -> approved callback body -> clearance satisfied -- so a clean result
  # resolves the gate regardless of which path lands, and the shared idempotent write never double-creates.
  describe '#run -- the released-hold callback satisfies the export-control clearance' do
    before { enable! }

    it 'a Cleared verdict drives an approved callback that flips the correlated user to verified + clear' do
      user = create(:user)
      ref = "User:#{user.id}"
      # The user is mid-clearance: verified identity, screening still pending (blocked at the gate).
      create(:export_control_clearance, :screening_pending, user: user, screening_provider: 'screening_service')
      expect(ExportControlClearance.current_clearance_satisfied?(user)).to be(false)

      held_subject(sdistributedid: '910001', subject_ref: ref)
      create(:pending_signup, subject_ref: ref, screening_id: 'scr-910',
                              callback_url: 'http://web/internal/v1/screening_result')

      # Capture the signed callback body the poller posts (instead of a live HTTP round-trip to the
      # receiver) and apply it exactly as the receiver would.
      captured = nil
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed) { |_u, body| captured = JSON.parse(body) }

      run_with([verdict(status: 'Cleared', shresult_id: '910001')])

      expect(captured['decision']).to eq('approved')
      expect(captured['correlation_id']).to eq(ref)

      ExportControl::ClearanceCallback.apply(captured)
      expect(ExportControlClearance.current_clearance_satisfied?(user)).to be(true)
    end

    it 'a True Hit drives a denied callback that leaves the user blocked (fail-closed)' do
      user = create(:user)
      ref = "User:#{user.id}"
      create(:export_control_clearance, :screening_pending, user: user, screening_provider: 'screening_service')

      held_subject(sdistributedid: '910002', subject_ref: ref)
      create(:pending_signup, subject_ref: ref, callback_url: 'http://web/internal/v1/screening_result')

      captured = nil
      allow(ExportControl::ScreeningServiceClient).to receive(:post_signed) { |_u, body| captured = JSON.parse(body) }

      run_with([verdict(status: 'True Hit', shresult_id: '910002')])

      expect(captured['decision']).to eq('denied')
      ExportControl::ClearanceCallback.apply(captured)
      expect(ExportControlClearance.current_clearance_satisfied?(user)).to be(false)
    end
  end
end
