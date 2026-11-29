# frozen_string_literal: true

require "rails/generators"
require "yaml"

module HasStateMachine
  module Generators
    class LintGenerator < Rails::Generators::Base
      # Standard ignores .rubocop.yml, so projects using both linters need both entries.
      CONFIG_FILES = %w[.standard.yml .rubocop.yml].freeze
      ENTRY = "has_state_machine"
      PLUGINS_KEY = /^plugins:[ \t]*\n/

      desc "Adds the has_state_machine lint plugin to .standard.yml and .rubocop.yml."

      def add_plugin
        files = CONFIG_FILES.select { |file| File.exist?(File.join(destination_root, file)) }
        say_status(:skip, "no .standard.yml or .rubocop.yml found", :yellow) if files.empty?

        files.each { |file| add_entry(file) }
      end

      private

      def add_entry(file)
        content = File.read(File.join(destination_root, file))
        document = YAML.parse(content)
        root = document.root if document
        if root && !(root.is_a?(Psych::Nodes::Mapping) && root.style == Psych::Nodes::Mapping::BLOCK)
          say_status(:skip, "#{file} is not a block-style mapping; add `#{ENTRY}` under `plugins:` by hand", :yellow)
          return
        end

        plugins = root.children.each_slice(2).find { |key, _| key.value == "plugins" }&.last if root

        if plugin_present?(plugins)
          say_status(:identical, file, :blue)
        elsif (indent = content[/#{PLUGINS_KEY}([ \t]*)-/o, 1])
          # Thor otherwise treats matching text anywhere in the file as already inserted.
          inject_into_file(file, "#{indent}- #{ENTRY}\n", after: PLUGINS_KEY, force: true)
        elsif plugins
          say_status(:skip, "#{file} has an unsupported plugins list; add `#{ENTRY}` under `plugins:` by hand", :yellow)
        else
          separator = (content.empty? || content.end_with?("\n")) ? "" : "\n"
          append_to_file(file, "#{separator}\nplugins:\n  - #{ENTRY}\n")
        end
      rescue Psych::SyntaxError
        say_status(:skip, "#{file} is not plain YAML; add `#{ENTRY}` under `plugins:` by hand", :yellow)
      end

      def plugin_present?(plugins)
        return false unless plugins.is_a?(Psych::Nodes::Sequence)

        plugins.children.any? do |plugin|
          name = plugin.is_a?(Psych::Nodes::Mapping) ? plugin.children.first : plugin
          name.is_a?(Psych::Nodes::Scalar) && name.value == ENTRY
        end
      end
    end
  end
end
