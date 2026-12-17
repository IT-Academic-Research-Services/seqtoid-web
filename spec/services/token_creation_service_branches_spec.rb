require "rails_helper"

# Coverage branch sweep for TokenCreationService. The main spec exercises the happy
# path (user_id, project claims, service_identity, expiration) against the real
# token_auth.py, which always succeeds -- so the `unless status.success?` FAILURE arm
# of generate_token is never taken. This pins it by stubbing Open3.capture3 to return
# a non-zero status; the test FAILS if that guard is inverted or removed (a healthy
# status would fall through to JSON.parse("") and raise a JSON::ParserError instead,
# and LogUtil.log_error would not be called).
RSpec.describe TokenCreationService, type: :service do
  create_users

  describe "#call when the token_auth script exits non-zero" do
    it "logs a TokenCreationError and raises it (the `unless status.success?` arm)" do
      stderr_text = "token_auth.py failed"
      error_msg = "Invalid token receivedError: generate_token: scripts/token_auth.py --create_token failed for user_id [#{@joe.id}]"
      failing_status = instance_double(Process::Status, success?: false)
      allow(Open3).to receive(:capture3).and_return(["", stderr_text, failing_status])

      json_logs = capture_logging(:info) do
        expect do
          TokenCreationService.call(user_id: @joe.id)
        end.to raise_error(IdentityController::TokenCreationError)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      error: hash_including(
                                        :stack,
                                        kind: IdentityController::TokenCreationError.name,
                                        message: error_msg
                                      ),
                                      level: "error",
                                      message: "#{IdentityController::TokenCreationError.name}: #{error_msg}",
                                      payload: hash_including(
                                        :command_status,
                                        command_stderr: stderr_text,
                                        # TokenCreationService explicitly converts user_id to a string for some reason
                                        user_id: @joe.id.to_s
                                      ))
    end
  end
end
