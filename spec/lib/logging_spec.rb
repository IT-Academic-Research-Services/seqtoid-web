require "rails_helper"
require Rails.root.join("lib", "logging").to_s

RSpec.describe Logging do
  let(:now_dt) { Time.current }
  let(:now_dt_str) { now_dt.utc.iso8601(6) }
  let(:thread) { Thread.current.object_id.to_s }
  let(:message) { "This is a fake message" }
  let(:logger) { SemanticLogger["LoggingTest"] }

  describe "create_json_logger" do
    before do
      travel_to(now_dt, with_usec: true)
    end

    after do
      travel_back
    end

    it "Will not log if lower log level" do
      json_logs = capture_logging(:info) do
        logger.debug(message)
      end

      expect(json_logs).to be_empty
    end

    it "logs JSON correctly" do
      json_logs = capture_logging(:info) do
        logger.info(message)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(:host,
                                      :line,
                                      application: "czid",
                                      environment: "test",
                                      file: "logging_spec.rb",
                                      level: "info",
                                      level_index: 2,
                                      message: message,
                                      name: "LoggingTest",
                                      request_id: nil,
                                      timestamp: now_dt_str,
                                      thread: thread,
                                      usr: nil)
      # TODO: Maybe remove unnecessary fields from the message, like :dd and :level_index
      expect(json_logs[0]).not_to include(:label, :method, :named_tags, :payload) # :dd, :level_index)
    end

    it "logs correctly when message is nil" do
      json_logs = capture_logging(:info) do
        logger.info(nil)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(:host,
                                      :line,
                                      application: "czid",
                                      environment: "test",
                                      file: "logging_spec.rb",
                                      level: "info",
                                      level_index: 2,
                                      name: "LoggingTest",
                                      request_id: nil,
                                      timestamp: now_dt_str,
                                      thread: thread,
                                      usr: nil)
      # TODO: Maybe remove unnecessary fields from the message, like :dd and :level_index
      expect(json_logs[0]).not_to include(:label, :message, :method, :named_tags, :payload) # :dd, :level_index)
    end

    it "logs exceptions correctly" do
      json_logs = capture_logging(:info) do
        logger.info(message, StandardError.new("foo"))
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(:host,
                                      :line,
                                      application: "czid",
                                      environment: "test",
                                      file: "logging_spec.rb",
                                      level: "info",
                                      level_index: 2,
                                      message: "StandardError: foo", # Note: value not the passed in message
                                      name: "LoggingTest",
                                      payload: { message: message }, # Note: the passed in message is moved here
                                      request_id: nil,
                                      timestamp: now_dt_str,
                                      thread: thread,
                                      usr: nil)
      # TODO: Maybe remove unnecessary fields from the message, like :dd and :level_index
      expect(json_logs[0]).not_to include(:label, :method, :named_tags) # :dd, :level_index)
    end

    it "logs correctly, even with fields added and removed" do
      json_logs = capture_logging(:info) do
        Logging.with_transformers(
          ->(log) { log.payload.delete(:foo) },
          ->(log) { log.payload[:tom] = "jones" }
        ) do
          logger.info(message, foo: "bar", module: "baz", zip: "zoom")
        end
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(:host,
                                      :line,
                                      application: "czid",
                                      environment: "test",
                                      file: "logging_spec.rb",
                                      level: "info",
                                      level_index: 2,
                                      message: message,
                                      name: "LoggingTest",
                                      payload: { module: "baz", tom: "jones", zip: "zoom" },
                                      request_id: nil,
                                      timestamp: now_dt_str,
                                      thread: thread,
                                      usr: nil)
      # TODO: Maybe remove unnecessary fields from the message, like :dd and :level_index
      expect(json_logs[0]).not_to include(:label, :method, :named_tags) # :dd, :level_index)
    end

    it "Extracts usr and request_id fields from named_tags" do
      request = ActionDispatch::TestRequest.create("action_dispatch.request_id" => SecureRandom.uuid)
      user = build_stubbed(:user, role: 0)

      json_logs = capture_logging(:info) do
        Logging.with_user_and_request(user, request) do
          logger.info(message, module: "baz")
        end
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(:host,
                                      :line,
                                      application: "czid",
                                      environment: "test",
                                      file: "logging_spec.rb",
                                      level: "info",
                                      level_index: 2,
                                      message: message,
                                      name: "LoggingTest",
                                      named_tags: {}, # Should be non-existent if empty, like other places, but isn't for some reason.
                                      payload: { module: "baz" },
                                      request_id: request.request_id,
                                      timestamp: now_dt_str,
                                      thread: thread,
                                      usr: { email: user.email, id: user.id, name: user.name })
      # TODO: Maybe remove unnecessary fields from the message, like :dd and :level_index
      expect(json_logs[0]).not_to include(:label, :method) # :dd, :level_index)
    end

    it "Will not log if anything if Logging::filters return false" do
      # Uses global and thread-local lists of filters
      # SemanticLogger.tagged("super-tag") do
      Logging.with_filters(->(log) { !log.message.include?('message we want excluded') }) do
        SemanticLogger.named_tagged(my_tag: "zip") do
          json_logs = capture_logging(:info) do
            logger.info("message we want excluded")
          end

          expect(json_logs).to be_empty

          json_logs = capture_logging(:info) do
            logger.info(message)
          end

          expect(json_logs.length).to eq(1)
          expect(json_logs[0]).to include(:host,
                                          :line,
                                          application: "czid",
                                          environment: "test",
                                          file: "logging_spec.rb",
                                          level: "info",
                                          level_index: 2,
                                          message: message,
                                          name: "LoggingTest",
                                          named_tags: { my_tag: "zip" },
                                          request_id: nil,
                                          timestamp: now_dt_str,
                                          thread: thread,
                                          usr: nil)
          expect(json_logs[0]).not_to include(:label, :method) # :dd, :level_index)
        end
      end
    end

    it "log correctly inside a method" do
      def log_it
        logger.info(message)
      end

      json_logs = capture_logging(:info) do
        log_it
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(:host,
                                      :line,
                                      application: "czid",
                                      environment: "test",
                                      file: "logging_spec.rb",
                                      label: "log_it",
                                      level: "info",
                                      level_index: 2,
                                      message: message,
                                      name: "LoggingTest",
                                      request_id: nil,
                                      timestamp: now_dt_str,
                                      thread: thread,
                                      usr: nil)
      # TODO: Maybe remove unnecessary fields from the message, like :dd and :level_index
      expect(json_logs[0]).not_to include(:method, :named_tags, :payload) # :dd, :level_index)
    end
  end
end
