# frozen_string_literal: true

require "lint_roller"
require "yaml"
require "has_state_machine/version"

module HasStateMachine
  module Lint
    class Plugin < LintRoller::Plugin
      CONFIG_PATH = File.expand_path("../../../config/default.yml", __dir__)
      COP = "HasStateMachine/StateChangeCallback"

      def about
        LintRoller::About.new(
          name: "has_state_machine",
          version: HasStateMachine::VERSION,
          homepage: "https://github.com/encampment/has_state_machine",
          description: "Lint rules for has_state_machine models."
        )
      end

      def supported?(context)
        context.engine == :rubocop
      end

      # Standard users cannot set cop options except through the plugin entry.
      def rules(_context)
        # Psych shipped with Ruby 2.7 does not provide safe_load_file.
        config = YAML.safe_load(File.read(CONFIG_PATH)) # rubocop:disable Style/YAMLFileRead
        config[COP]["ModelPaths"] = Array(@config["model_paths"]) if @config["model_paths"]

        LintRoller::Rules.new(type: :object, config_format: :rubocop, value: config)
      end
    end
  end
end
