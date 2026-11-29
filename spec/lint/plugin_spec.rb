# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# A temp app avoids applying its .rubocop.yml to the gem's own lint.
RSpec.describe "has_state_machine lint plugin" do
  # Plain-text formatters drop backticks around code in messages.
  let(:message) { /after_commit`? branches on `?saved_change_to_status\?/ }
  let(:plugin_entry) { "plugins:\n  - has_state_machine\n" }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      write("app/models/order.rb", <<~RUBY)
        class Order < ApplicationRecord
          include Trackable

          after_commit :ship, if: :saved_change_to_status?
        end
      RUBY
      example.run
    end
  end

  def write(path, source)
    FileUtils.mkdir_p(File.dirname(File.join(@dir, path)))
    File.write(File.join(@dir, path), source)
  end

  def concern(path)
    write(path, <<~RUBY)
      module Trackable
        extend ActiveSupport::Concern

        included do
          has_state_machine states: %i[pending done]
        end
      end
    RUBY
  end

  def lint(*command)
    env = {"BUNDLE_GEMFILE" => File.expand_path("../../Gemfile", __dir__)}
    output, status = Open3.capture2e(env, "bundle", "exec", *command, chdir: @dir)
    expect(status.exitstatus).to be_between(0, 1), output
    output
  end

  it "requires the gem without loading Rails or RuboCop" do
    output = lint("ruby", "-e", <<~RUBY)
      require "has_state_machine"
      abort "unexpected runtime loaded" if defined?(Rails) || defined?(RuboCop)
      puts HasStateMachine.autoload?(:Lint)
    RUBY

    expect(output.strip).to eq("has_state_machine/lint")
  end

  it "reports a concern's machine under RuboCop" do
    concern("app/models/concerns/trackable.rb")
    write(".rubocop.yml", plugin_entry)

    expect(lint("rubocop", "--cache", "false")).to match(message)
  end

  it "reports a concern's machine under Standard" do
    concern("app/models/concerns/trackable.rb")
    write(".standard.yml", plugin_entry)

    expect(lint("standardrb")).to match(message)
  end

  it "reads model_paths from the plugin entry under Standard" do
    concern("lib/trackable.rb")
    write(".standard.yml", <<~YAML)
      plugins:
        - has_state_machine:
            model_paths:
              - app/models/**/*.rb
              - lib/**/*.rb
    YAML

    expect(lint("standardrb")).to match(message)
  end

  it "does not see a concern outside model_paths" do
    concern("lib/trackable.rb")
    write(".standard.yml", plugin_entry)

    expect(lint("standardrb")).not_to match(message)
  end
end
