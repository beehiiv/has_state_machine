# frozen_string_literal: true

module HasStateMachine
  # Linters require the gem by name without Rails; only resolving Lint loads RuboCop.
  autoload :Lint, "has_state_machine/lint"
end

return unless defined?(Rails::Railtie)

require "has_state_machine/railtie"
require "has_state_machine/core_ext/string"
require "has_state_machine/definition"
require "has_state_machine/deprecation"

ActiveRecord::Base.include HasStateMachine::Definition if defined?(ActiveRecord)
