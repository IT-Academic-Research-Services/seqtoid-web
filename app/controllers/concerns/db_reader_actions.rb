# frozen_string_literal: true

# Runs the listed controller actions on the database reader (see config/initializers/db_reader.rb).
# Declare it AFTER the auth/access before_actions: callbacks run in declaration order, so those keep
# running on the primary and only the action body (and any later callbacks) moves to the reader.
#
#   include DbReaderActions
#   read_from_replica only: [:index, :dimensions]
module DbReaderActions
  extend ActiveSupport::Concern

  class_methods do
    def read_from_replica(only:)
      around_action :run_on_db_reader, only: only
    end
  end

  private

  def run_on_db_reader(&block)
    DbReader.with_reader(&block)
  end
end
