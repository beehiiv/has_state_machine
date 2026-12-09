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

  it "maps plugin options onto ExternalCallInTransaction" do
    require "has_state_machine/lint"

    config = HasStateMachine::Lint::Plugin.new(
      "external_constants" => "Foo",
      "additional_external_constants" => "Bar",
      "ignored_suffixes" => "Client"
    ).rules(nil).value.fetch("HasStateMachine/ExternalCallInTransaction")

    expect(config["ExternalConstants"]).to eq(["Foo"])
    expect(config["AdditionalExternalConstants"]).to eq(["Bar"])
    expect(config["IgnoredSuffixes"]).to eq(["Client"])
  end

  describe "HasStateMachine/ExternalCallInTransaction" do
    let(:external_call_message) { /External call \(`?(Net::HTTP|Stripe::PaymentIntent)`?\) reached from `?after_transition`?/ }

    def external_call(call)
      write("app/services/workflow/order/paid.rb", <<~RUBY)
        class Workflow::Order::Paid < HasStateMachine::State
          state_options transactional: true

          after_transition do
            #{call}
          end
        end
      RUBY
    end

    it "stays pending until enabled under RuboCop" do
      external_call('Net::HTTP.get(URI("https://example.com"))')
      write(".rubocop.yml", plugin_entry)

      expect(lint("rubocop", "--cache", "false", "app/services/workflow/order/paid.rb"))
        .not_to match(external_call_message)
    end

    it "reports a default HTTP client call under RuboCop" do
      external_call('Net::HTTP.get(URI("https://example.com"))')
      write(".rubocop.yml", plugin_entry)

      expect(lint("rubocop", "--cache", "false", "--enable-pending-cops", "app/services/workflow/order/paid.rb"))
        .to match(external_call_message)
    end

    it "reads additional_external_constants from the plugin entry under Standard" do
      external_call("Stripe::PaymentIntent.cancel(object.stripe_id)")
      write(".standard.yml", <<~YAML)
        plugins:
          - has_state_machine:
              additional_external_constants:
                - Stripe
      YAML

      expect(lint("standardrb", "--enable-pending-cops", "app/services/workflow/order/paid.rb"))
        .to match(external_call_message)
    end
  end
end
