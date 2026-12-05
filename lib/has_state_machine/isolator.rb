# frozen_string_literal: true

require "has_state_machine/state"

module HasStateMachine
  # Rails delays BEGIN/SAVEPOINT until the first SQL query, so a before_transition
  # callback that performs HTTP before any query would otherwise miss Isolator.
  module Isolator
    module StateExtension
      private

      def before_transactional_callbacks
        if defined?(::Isolator) && ::Isolator.enabled?
          connection = ActiveRecord::Base.connection
          connection.materialize_transactions if connection.respond_to?(:materialize_transactions)
        end

        super
      end
    end
  end
end

HasStateMachine::State.prepend(HasStateMachine::Isolator::StateExtension)
