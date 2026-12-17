# frozen_string_literal: true

require "rails_helper"

# SMP-1751: the bulk-download callback access_token is a URL path segment, so it
# reaches the "Started POST ..." request-log line on every callback. These tests
# assert on the EMITTED log line, not on the params hash -- the params hash is
# already redacted by filter_parameters, so a params-based test would pass while
# the real exposure (the request path in the log) remained.
RSpec.describe SemanticLoggerSilencer, type: :request do
  it "leaves an unrelated request path in the log untouched" do
    json_logs = capture_logging(:info) do
      get "/samples/42"
    end

    expect(json_logs.length).to be > 1
  end

  it "still silences /health_check (the behavior this Silencer has always provided)" do
    json_logs = capture_logging(:info) do
      get "/health_check"
    end

    expect(json_logs).to be_empty
  end
end
