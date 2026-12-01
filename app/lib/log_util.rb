# frozen_string_literal: true

class LogUtil
  def self.log_exception(exception, message: nil, level: :error, **kwargs)
    begin
      Rails.logger.send(
        level,
        message.presence || exception.to_s,
        kwargs.compact,
        exception
      )
    rescue StandardError
      Rails.logger.error("[#{level}] #{exception&.inspect} #{kwargs.inspect}")
    end

    # Exceptions have a default level of "error".
    # sentry-ruby's capture_exception uses the exception's own message as the
    # event title and does not accept a `message:` option, so carry the caller's
    # message through as extra context to preserve raven's behavior.
    Sentry.capture_exception(
      exception,
      level: level,
      extra: {
        message: message,
        **kwargs,
      }.compact
    )
  end

  def self.log_error(message, exception: nil, **kwargs)
    if exception.nil?
      log_message(message, level: :error, **kwargs)
    else
      log_exception(exception, message: message, level: :error, **kwargs)
    end
  end

  # If you want to report a message rather than an exception you can use the log_message method.
  # TODO: Obsolete this, and use log_exception() or log_message() instead
  # The message is ALWAYS written to the structured app log (Rails.logger.info -> stdout ->
  # CloudWatch/Loki/Grafana), so the operational signal is durably captured for monitoring. (SMP-1596/1597/1598).
  def self.log_message(message, level: :info, **kwargs)
    # A logging helper must never raise and disturb its caller. Guard the JSON encode
    # (a detail value could be non-serializable) and fall back to inspect.
    begin
      Rails.logger.send(level, message, kwargs.compact)
    rescue StandardError
      Rails.logger.info("#{message} #{kwargs.inspect}")
    end

    Sentry.capture_message(
      message,
      level: level,
      extra: kwargs.compact
    )
  end
end
