require "rails_helper"

RSpec.describe LogUtil do
  let(:message) { "This is a fake message" }
  let(:zero_division_message) { "divided by 0" }

  let(:zero_division_error) do
    exception = ZeroDivisionError.new(zero_division_message)
    exception.set_backtrace(caller)
    exception
  end

  let(:details) do
    {
      detail1: "this is a detail",
      detail2: 2,
      detail3: "this is another detail",
    }
  end

  describe "#log_exception" do
    it "should log exception with no message or details" do
      expect(Sentry).not_to receive(:capture_message)
      expect(Sentry).to receive(:capture_exception).with(
        zero_division_error,
        hash_including(level: :error, extra: {})
      )

      json_logs = capture_logging(:info) do
        LogUtil.log_exception(zero_division_error)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      error: hash_including(:stack, kind: ZeroDivisionError.name, message: zero_division_message),
                                      level: "error",
                                      message: "#{zero_division_error.class}: #{zero_division_message}")
      expect(json_logs[0]).not_to include(:detail1, :detail2, :detail3)
    end

    it "should log exception with message and details" do
      expect(Sentry).not_to receive(:capture_message)
      expect(Sentry).to receive(:capture_exception).with(
        zero_division_error,
        hash_including(level: :error, extra: { message: message, **details })
      )

      json_logs = capture_logging(:info) do
        LogUtil.log_exception(zero_division_error, message: message, **details)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      error: hash_including(:stack, kind: ZeroDivisionError.name, message: zero_division_message),
                                      level: "error",
                                      message: "#{zero_division_error.class}: #{zero_division_message}",
                                      payload: { message: "This is a fake message", **details })
    end

    it "should log error with details at requested level" do
      expect(Sentry).not_to receive(:capture_message)
      expect(Sentry).to receive(:capture_exception).with(
        zero_division_error,
        hash_including(level: :debug, extra: { message: message, **details })
      )

      json_logs = capture_logging(:debug) do
        LogUtil.log_error(message, level: :debug, exception: zero_division_error, **details)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      error: hash_including(:stack, kind: ZeroDivisionError.name, message: zero_division_message),
                                      level: "debug",
                                      message: "#{zero_division_error.class}: #{zero_division_message}",
                                      payload: { message: "This is a fake message", **details })
    end
  end

  describe "#log_error" do
    it "should log error" do
      expect(Sentry).not_to receive(:capture_message)
      expect(Sentry).to receive(:capture_exception).with(
        zero_division_error,
        hash_including(level: :error, extra: { message: message })
      )

      json_logs = capture_logging(:info) do
        LogUtil.log_error(message, exception: zero_division_error)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      error: hash_including(:stack, kind: ZeroDivisionError.name, message: zero_division_message),
                                      level: "error",
                                      message: "#{zero_division_error.class}: #{zero_division_message}")
      expect(json_logs[0]).not_to include(:detail1, :detail2, :detail3)
    end

    it "should log error with details" do
      expect(Sentry).not_to receive(:capture_message)
      expect(Sentry).to receive(:capture_exception).with(
        zero_division_error,
        hash_including(level: :error, extra: { message: message, **details })
      )

      json_logs = capture_logging(:info) do
        LogUtil.log_error(message, exception: zero_division_error, **details)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      error: hash_including(:stack, kind: ZeroDivisionError.name, message: zero_division_message),
                                      level: "error",
                                      message: "#{zero_division_error.class}: #{zero_division_message}",
                                      payload: { message: "This is a fake message", **details })
    end

    it "should log message if exception is missing" do
      expect(Sentry).to receive(:capture_message).with(
        message,
        hash_including(level: :error, extra: details)
      )
      expect(Sentry).not_to receive(:capture_exception)

      json_logs = capture_logging(:info) do
        LogUtil.log_error(message, **details)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      level: "error",
                                      message: message,
                                      payload: details)
      expect(json_logs[0]).not_to include(:error)
    end
  end

  describe "#log_message" do
    it "should log message" do
      expect(Sentry).to receive(:capture_message).with(message, hash_including(level: :info, extra: {}))
      expect(Sentry).not_to receive(:capture_exception)

      json_logs = capture_logging(:info) do
        LogUtil.log_message(message)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      level: "info",
                                      message: message)
      expect(json_logs[0]).not_to include(:error)
    end

    it "should log message with details" do
      expect(Sentry).to receive(:capture_message).with(message, hash_including(level: :info, extra: details))
      expect(Sentry).not_to receive(:capture_exception)

      json_logs = capture_logging(:info) do
        LogUtil.log_message(message, **details)
      end

      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      level: "info",
                                      message: message,
                                      payload: details)
      expect(json_logs[0]).not_to include(:error)
    end

    it "should log with details at requested level" do
      expect(Sentry).to receive(:capture_message).with(message, hash_including(level: :warn, extra: details))
      expect(Sentry).not_to receive(:capture_exception)

      json_logs = capture_logging(:info) do
        LogUtil.log_message(message, level: :warn, **details)
      end
      expect(json_logs.length).to eq(1)
      expect(json_logs[0]).to include(environment: "test",
                                      level: "warn",
                                      message: message,
                                      payload: details)
      expect(json_logs[0]).not_to include(:error)
    end
  end
end
