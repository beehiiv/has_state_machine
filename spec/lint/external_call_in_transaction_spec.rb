# frozen_string_literal: true

require "rubocop"
require "rubocop/rspec/cop_helper"
require "rubocop/rspec/expect_offense"
require "rubocop/cop/has_state_machine/external_call_in_transaction"

RSpec.describe RuboCop::Cop::HasStateMachine::ExternalCallInTransaction do
  include CopHelper
  include RuboCop::RSpec::ExpectOffense

  subject(:cop) { described_class.new(config) }

  let(:message) { format(described_class::MSG, const: "Faraday", hook: "before_transition") }

  let(:outer_transaction_warning) do
    "On Rails < 7.2, `after_transition_commit` can run inside an open outer transaction; " \
      "enqueue the call or run it outside that transaction."
  end

  let(:cop_options) do
    {
      "ExternalConstants" => %w[Net::HTTP HTTParty Faraday HTTPX RestClient Excon Typhoeus OpenURI],
      "AdditionalExternalConstants" => %w[Stripe CalCom Cloudflare BeehiivMta::SendingDomains Aws::S3],
      "IgnoredSuffixes" => %w[Worker Job]
    }
  end

  let(:config) do
    RuboCop::Config.new("HasStateMachine/ExternalCallInTransaction" => cop_options)
  end

  it "flags a direct HTTP call inside after_transition of a transactional state" do
    expect_offense(<<~RUBY)
      class Workflow::Post::Published < HasStateMachine::State
        state_options transactional: true

        after_transition do
          Net::HTTP.get(URI("https://example.com"))
          ^^^^^^^^^ External call (`Net::HTTP`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "flags an external call reached through nested private helper methods" do
    expect_offense(<<~RUBY)
      module Workflow
        class Domain::Added < HasStateMachine::State
          state_options transactional: true, transitions_to: %i[pending]

          before_transition do
            create_hostname
            rollback_transition if errors.any?
          end

          private

          def create_hostname
            add_or_adopt
          end

          def add_or_adopt
            ::Cloudflare::CustomHostnames::Add.call(domain: object.domain)
            ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ External call (`Cloudflare::CustomHostnames::Add`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      end
    RUBY
  end

  it "flags a symbol callback and a lambda condition that reach an external client" do
    expect_offense(<<~RUBY)
      class Workflow::Payment::Canceled < HasStateMachine::State
        state_options transactional: true

        after_transition :cancel_intent, if: -> { Faraday.get("https://example.com").success? }
                                                  ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}

        private

        def cancel_intent
          ::Stripe::PaymentIntent.cancel(object.stripe_id)
          ^^^^^^^^^^^^^^^^^^^^^^^ External call (`Stripe::PaymentIntent`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "flags external client construction inside a transactional helper" do
    expect_offense(<<~RUBY)
      class Workflow::AudioFile::Uploaded < HasStateMachine::State
        state_options transactional: true

        before_transition do
          file_exists?
        end

        private

        def file_exists?
          s3_client.head_object(bucket: "tmp", key: object.key)
        end

        def s3_client
          @s3_client ||= Aws::S3::Client.new
                         ^^^^^^^^^^^^^^^ External call (`Aws::S3::Client`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "does not flag calls in after_transition_commit" do
    expect_no_offenses(<<~RUBY)
      class Workflow::AudioFile::Uploaded < HasStateMachine::State
        state_options transactional: true

        after_transition_commit do
          presign_url
        end

        private

        def presign_url
          Aws::S3::Presigner.new.presigned_url(:get_object)
        end
      end
    RUBY
  end

  it "does not flag calls when transactional: true is absent or false" do
    expect_no_offenses(<<~RUBY)
      class Workflow::Show::Submitted < HasStateMachine::State
        state_options transitions_to: %i[live]

        before_transition do
          Net::HTTP.get(URI("https://example.com"))
        end
      end

      class Workflow::Show::Archived < HasStateMachine::State
        state_options transactional: false

        after_transition do
          Stripe::PaymentIntent.cancel(object.stripe_id)
        end
      end
    RUBY
  end

  it "does not flag background worker or job enqueues" do
    expect_no_offenses(<<~RUBY)
      class Workflow::Post::Published < HasStateMachine::State
        state_options transactional: true

        after_transition do
          Stripe::CancelSubscriptionWorker.perform_async(object.id)
          CalCom::SyncJob.perform_later(object.id)
          Cloudflare::CachePurger.perform_async(object.id)
        end
      end
    RUBY
  end

  it "does not flag rescue clauses, bare constant reads, or sibling namespaces" do
    expect_no_offenses(<<~RUBY)
      class Workflow::Email::Removed < HasStateMachine::State
        state_options transactional: true

        before_transition do
          BeehiivMta::DomainCutover.where(id: object.id).destroy_all
          log_error(Stripe::API_VERSION)
        rescue Aws::S3::Errors::NotFound
          nil
        end
      end
    RUBY
  end

  it "handles mutually recursive helper methods without looping" do
    expect_offense(<<~RUBY)
      class Workflow::Post::Live < HasStateMachine::State
        state_options transactional: true

        after_transition :first_step

        private

        def first_step
          second_step
        end

        def second_step
          first_step if retry?
          CalCom::EventTypeCreator.call(object)
          ^^^^^^^^^^^^^^^^^^^^^^^^ External call (`CalCom::EventTypeCreator`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "reports an external call once when both hooks reach the same helper" do
    expect_offense(<<~RUBY)
      class Workflow::Post::Live < HasStateMachine::State
        state_options transactional: true

        before_transition :call_remote
        after_transition :call_remote

        private

        def call_remote
          HTTParty.post("https://example.com")
          ^^^^^^^^ External call (`HTTParty`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "does not require an itblock predicate for ordinary callback blocks" do
    if RuboCop::AST::Node.method_defined?(:itblock_type?)
      predicate = RuboCop::AST::Node.instance_method(:itblock_type?)
      RuboCop::AST::Node.send(:undef_method, :itblock_type?)
    end

    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition { Faraday.get(url) }
                            ^^^^^^^ #{message}
      end
    RUBY
  ensure
    RuboCop::AST::Node.send(:define_method, :itblock_type?, predicate) if predicate
  end

  {"7.2.0" => false, "7.2.3" => true}.each do |rails_version, receives_target|
    it "uses locked ActiveSupport #{rails_version} for negative-arity binding" do
      allow(config).to receive(:gem_versions_in_target).and_return("activesupport" => Gem::Version.new(rails_version))

      source = <<~RUBY
        class TransactionalState
          state_options transactional: true
          before_transition { |*extras, state| state&.notify }

          def notify
            Faraday.get(url)
          end
        end
      RUBY
      if receives_target
        expect_offense(source.sub("    Faraday.get(url)\n", "    Faraday.get(url)\n    ^^^^^^^ #{message}\n"))
      else
        expect_no_offenses(source)
      end
    end
  end

  {"7.2.0" => false, "7.2.2" => false, "7.2.3" => true, "8.0.0" => false,
   "8.0.1" => false, "8.0.2" => true, "8.1.0" => true}.each do |rails_version, receives_target|
    context "with target Rails #{rails_version}" do
      let(:config) do
        RuboCop::Config.new(
          "AllCops" => {"TargetRailsVersion" => rails_version},
          "HasStateMachine/ExternalCallInTransaction" => cop_options
        )
      end

      it "matches negative-arity callback binding" do
        annotation = if receives_target
          "    ^^^^^^^ #{message}\n"
        else
          ""
        end
        source = <<~RUBY
          class TransactionalState
            state_options transactional: true
            before_transition { |*extras, state| state&.notify }

            def notify
              Faraday.get(url)
          #{annotation}  end
          end
        RUBY
        if receives_target
          expect_offense(source)
        else
          expect_no_offenses(source)
        end
      end
    end
  end

  ["define_method(:disable_transactions)", "define_singleton_method(:disable_transactions)"].each do |definition|
    it "ignores state_options deferred inside #{definition}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{definition} { state_options transactional: false }
          before_transition { Faraday.get(url) }
                              ^^^^^^^ #{message}
        end
      RUBY
    end

    it "keeps a later direct state_options declaration after #{definition}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{definition} { state_options transactional: true }
          state_options transactional: false
          before_transition { Faraday.get(url) }
        end
      RUBY
    end
  end

  ["-> { Faraday.get(url) }", "proc { Faraday.get(url) }", "Proc.new { Faraday.get(url) }",
    "lambda { Faraday.get(url) }"].each do |deferred|
    it "does not execute a proc merely constructed by a callback: #{deferred}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition { @pending = #{deferred} }
        end
      RUBY
    end
  end

  ["-> { Faraday.get(url) }.call", "proc { Faraday.get(url) }[]"].each do |invoked|
    it "checks a proc immediately invoked by a callback: #{invoked}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition { #{invoked} }
                              #{" " * invoked.index("Faraday")}^^^^^^^ #{message}
        end
      RUBY
    end
  end

  ["before_transition { Faraday.get(url) } if false",
    "after_transition :notify unless true", "false && before_transition(:notify)"].each do |registration|
    it "ignores unreachable registration #{registration}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{registration}

          def notify
            Faraday.get(url)
          end
        end
      RUBY
    end
  end

  ["-> { def notify; end }", "proc { def notify; end }", "Proc.new { def notify; end }"].each do |deferred|
    it "does not replace an installed helper with a deferred definition in #{deferred}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition :notify

          def notify
            Faraday.get(url)
            ^^^^^^^ #{message}
          end

          REDEFINE = #{deferred}
        end
      RUBY
    end
  end

  it "keeps a later direct helper definition after a deferred definition" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition :notify

        def notify
          Faraday.get(url)
        end

        REDEFINE = -> { def notify; Faraday.get(url); end }

        def notify
        end
      end
    RUBY
  end

  ["transactional: false, **opts", "**opts", "**{**opts}"].each do |options|
    it "resolves a simple local hash in #{options}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          opts = {transactional: true}
          state_options(#{options})
          before_transition { Faraday.get(url) }
                              ^^^^^^^ #{message}
        end
      RUBY
    end
  end

  ["transactional: true, **options", "transactional: false, **options",
    "**opts, transactional: false"].each do |options|
    it "does not infer transactional true through an unknown or false override in #{options}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          opts = {transactional: true}
          state_options(#{options})
          before_transition { Faraday.get(url) }
        end
      RUBY
    end
  end

  it "does not inherit transactional: true from a nested class" do
    expect_no_offenses(<<~RUBY)
      class Workflow::Post::Live < HasStateMachine::State
        class Nested < HasStateMachine::State
          state_options transactional: true
        end

        after_transition do
          Net::HTTP.get(URI("https://example.com"))
        end
      end
    RUBY
  end

  it "flags duplicate call sites separately" do
    expect_offense(<<~RUBY)
      class Workflow::Post::Live < HasStateMachine::State
        state_options transactional: true

        after_transition do
          notify_remote
          notify_again
        end

        private

        def notify_remote
          HTTParty.post("https://example.com/one")
          ^^^^^^^^ External call (`HTTParty`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end

        def notify_again
          HTTParty.post("https://example.com/two")
          ^^^^^^^^ External call (`HTTParty`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "uses the last state_options call in the scope" do
    expect_no_offenses(<<~RUBY)
      class Workflow::Post::Live < HasStateMachine::State
        state_options transactional: true
        state_options transactional: false

        after_transition do
          HTTParty.post("https://example.com")
        end
      end
    RUBY
  end

  [
    "**{transactional: true}",
    "**{**{transactional: true}}",
    "transactional: false, **{transactional: true}",
    "**options, **{transactional: true}"
  ].each do |options|
    it "recognizes transactional options in #{options}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options(#{options})
          before_transition { Faraday.get(url) }
                              ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      RUBY
    end
  end

  ["**{transactional: false}", "**options"].each do |options|
    it "does not enable transactions from #{options}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options(#{options})
          before_transition { Faraday.get(url) }
        end
      RUBY
    end
  end

  it "uses the last transactional option after expanding literal keyword splats" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options(**{transactional: true}, transactional: false)
        before_transition { Faraday.get(url) }
      end
    RUBY
  end

  [
    "state_options transactional: false if false",
    "state_options transactional: false if nil",
    "state_options transactional: false unless true",
    "if false; state_options transactional: false; end",
    "if true; nil; else; state_options transactional: false; end",
    "false && state_options(transactional: false)",
    "true || state_options(transactional: false)"
  ].each do |declaration|
    it "ignores unreachable declaration #{declaration}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{declaration}
          before_transition { Faraday.get(url) }
                              ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      RUBY
    end
  end

  it "does not enable transactions from an unreachable declaration" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true if false
        before_transition { Faraday.get(url) }
      end
    RUBY
  end

  it "keeps identical class scopes under different namespaces distinct" do
    expect_offense(<<~RUBY)
      module A
        class Live
          state_options transactional: true
          before_transition :notify

          def notify
            Faraday.get(url)
            ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      end

      module B
        class Live
          state_options transactional: true
          before_transition :notify

          def notify
            Faraday.get(url)
            ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      end
    RUBY
  end

  [
    "before_transition { |response = Faraday.get(url)| store(response) }",
    "before_transition { |response: Faraday.get(url)| store(response) }",
    "before_transition(&->(response = Faraday.get(url)) { store(response) })",
    "before_transition(&proc { |response = Faraday.get(url)| })",
    "before_transition { |state, response = Faraday.get(url)| state.store(response) }"
  ].each do |callback|
    it "inspects omitted defaults in #{callback}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{callback}
          #{" " * callback.index("Faraday")}^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      RUBY
    end
  end

  [
    "before_transition(&-> { Faraday.get(url) })",
    "before_transition(&proc { Faraday.get(url) })",
    "before_transition(&Proc.new { Faraday.get(url) })",
    "before_transition(&lambda { Faraday.get(url) })"
  ].each do |callback|
    it "inspects inline block-pass callback #{callback}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{callback}
          #{" " * callback.index("Faraday")}^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      RUBY
    end
  end

  [
    "before_transition { |state = other| state.notify }",
    "before_transition(&->(state = other) { state.notify })",
    "before_transition { |*states| states.notify }"
  ].each do |callback|
    it "does not treat an unsupplied or rest callback parameter as the state in #{callback}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{callback}

          def notify
            Faraday.get(url)
          end
        end
      RUBY
    end
  end

  [
    "before_transition { |state, response = other| state.notify }",
    "before_transition(&->(state, response = other) { state.notify })",
    "before_transition { |response = other, state| state.notify }",
    "before_transition { |*extras, state| state.notify }",
    "before_transition(&->(*extras, state) { state.notify })"
  ].each do |callback|
    it "follows the state parameter Rails supplies in #{callback}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{callback}

          def notify
            Faraday.get(url)
            ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      RUBY
    end
  end

  ["def disable_transactions", "def self.disable_transactions"].each do |definition|
    it "ignores state_options inside #{definition}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition { Faraday.get(url) }
                             ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}

          #{definition}
            state_options transactional: false
          end
        end
      RUBY
    end

    it "does not enable transactions from state_options inside #{definition}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          after_transition { Faraday.get(url) }

          #{definition}
            state_options transactional: true
          end
        end
      RUBY
    end
  end

  [
    [":notify", "response = Faraday.get(url)", ""],
    [":notify", "response = Faraday.get(url)", "response"],
    ["{ notify }", "response = Faraday.get(url)", ""],
    ["{ notify(*[]) }", "response = Faraday.get(url)", ""],
    ["{ notify(*[[]].flatten) }", "response = Faraday.get(url)", ""],
    ["{ |state| state.notify }", "response = Faraday.get(url)", ""],
    ["{ notify(:first, :last) }", "first, response = Faraday.get(url), last", ""],
    ["{ notify([:a, :b]) }", "(a, b), response = Faraday.get(url)", ""],
    ["{ notify }", "response: Faraday.get(url)", ""]
  ].each do |callback, parameters, body|
    it "checks omitted defaults in notify(#{parameters}) reached from #{callback} with body #{body.inspect}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition #{callback}

          def notify(#{parameters})
                     #{" " * parameters.index("Faraday")}^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
            #{body}
          end
        end
      RUBY
    end
  end

  [
    ["notify(:response)", "response = Faraday.get(url)"],
    ["notify(*[:response])", "response = Faraday.get(url)"],
    ["notify(*[*[:response]])", "response = Faraday.get(url)"],
    ["notify(*[:first, :response, :last])", "first, response = Faraday.get(url), last"],
    ["notify(:first, :response, :last)", "first, response = Faraday.get(url), last"],
    ["notify([:a, :b], :response)", "(a, b), response = Faraday.get(url)"],
    ["notify(response: :response)", "response: Faraday.get(url)"]
  ].each do |call, parameters|
    it "does not check supplied defaults in notify(#{parameters}) reached from #{call}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition { #{call} }

          def notify(#{parameters})
          end
        end
      RUBY
    end
  end

  it "checks defaults omitted at a later call site even if an earlier call supplies them" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition { notify(:response); notify }

        def notify(response = request)
        end

        def request
          Faraday.get(url)
          ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "flags a safe-navigation call from an array unless condition" do
    expect_offense(<<~RUBY)
      class Workflow::Post::Live < HasStateMachine::State
        state_options transactional: true

        after_transition :notify, unless: [:skip?, -> { false }]

        private

        def skip?
          Excon&.get(url)
          ^^^^^ External call (`Excon`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end

        def notify
        end
      end
    RUBY
  end

  it "follows explicit self calls and numbered callback blocks in a module" do
    expect_offense(<<~RUBY)
      module TransactionalState
        self.state_options transactional: false
        self.state_options transactional: true

        self.before_transition { self.notify(_1) }

        def notify(record)
          Faraday.post(record.url)
          ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  [
    "|state| state.notify",
    "|state| state&.notify",
    "_1.notify",
    "|state| records.each { state.notify }",
    "|state| records.each { |other| state.notify }",
    "|state| records.each { state = other }; state.notify",
    "|state| state = state.notify",
    "|state| state ||= other; state.notify"
  ].each do |body|
    it "follows callback-target helper calls from #{body}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition { #{body} }

          def notify
            Faraday.post(url)
            ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      RUBY
    end
  end

  [
    "|state| state = other; state.notify",
    "|state| state, other = records; state.notify",
    "|state| records.each { |state| state.notify }",
    "|state| records.each { |other; state| state.notify }",
    "|state| records.each { |state = other| state.notify }",
    "|state, other| other.notify"
  ].each do |body|
    it "does not follow rebound, shadowed, or unrelated receivers from #{body}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition { #{body} }

          def notify
            Faraday.post(url)
          end
        end
      RUBY
    end
  end

  it "preserves the callback target outside a nested block that shadows it" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        after_transition do |state|
          records.each do |state|
            state = other
            state.unrelated
          end
          state.notify
        end

        def unrelated
          Net::HTTP.get(url)
        end

        def notify
          Faraday.post(url)
          ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  [
    "state = other if replace?",
    "state = other unless keep?",
    "if replace?; state = other; else; state.url; end",
    "replace? ? state = other : state.url",
    "replace? && (state = other)",
    "keep? || (state = other)"
  ].each do |assignment|
    it "preserves the callback target after conditional assignment #{assignment}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition do |state|
            #{assignment}
            state.notify
          end

          def notify
            Faraday.post(url)
            ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      RUBY
    end
  end

  [
    "if replace?; state = other; else; state = another; end",
    "if (state = other); state.url; end",
    "state = other; state = another if replace?"
  ].each do |assignment|
    it "does not follow a receiver rebound on every path by #{assignment}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition do |state|
            #{assignment}
            state.notify
          end

          def notify
            Faraday.post(url)
          end
        end
      RUBY
    end
  end

  it "keeps receiver changes local to each conditional branch" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        after_transition do |state|
          if replace?
            state = other
            state.unrelated
          else
            state.notify
          end
        end

        def unrelated
          Net::HTTP.get(url)
        end

        def notify
          Faraday.post(url)
          ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "does not carry the callback parameter into helper bodies or other callbacks" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        after_transition { |state| state.notify }
        before_transition { state = other; state.check_remote }

        def notify(state = nil)
          state.check_remote
        end

        def check_remote
          Faraday.post(url)
        end
      end
    RUBY
  end

  it "still checks direct external calls after the callback target is rebound" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        after_transition do |state|
          state = other
          Faraday.post(state.url)
          ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "checks external calls in nested block parameter defaults" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        after_transition do |state|
          records.each do |record = Faraday.get(url)|
                                    ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
            state.notify(record)
          end
        end
      end
    RUBY
  end

  context "with Ruby 3.4 implicit-it blocks" do
    let(:ruby_version) { 3.4 }

    it "checks direct external calls in implicit-it callbacks" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition { Faraday.post(it.object.url) }
                             ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      RUBY
    end

    it "follows helpers on the implicit callback target" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition { it.notify }

          def notify
            Faraday.post(url)
            ^^^^^^^ External call (`Faraday`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      RUBY
    end
  end

  [
    "if: :check_remote",
    "unless: :check_remote",
    "if: [:check_remote, -> { true }]",
    "unless: [-> { self.check_remote }, :skip?]",
    "if: ->(record) { check_remote(record) }",
    "unless: -> { check_remote(_1) }"
  ].each do |condition|
    it "follows helper calls from #{condition}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition :notify, #{condition}

          def check_remote(record = nil)
            Net::HTTP.get(url)
            ^^^^^^^^^ External call (`Net::HTTP`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end
        end
      RUBY
    end
  end

  it "checks every positional callback symbol" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition :local_work, :notify

        def local_work
        end

        def notify
          RestClient.post(url)
          ^^^^^^^^^^ External call (`RestClient`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "does not follow a nested class's helper or state_options" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        after_transition :notify

        class Nested
          state_options transactional: false

          def notify
            Faraday.get(url)
          end
        end

        def notify
        end
      end
    RUBY
  end

  it "keeps the outer scope transactional when a nested class disables transactions" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        class Nested
          state_options transactional: false
        end

        after_transition do
          HTTPX.get(url)
          ^^^^^ External call (`HTTPX`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  it "clears transactional: true when the last state_options omits it" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        state_options transitions_to: [:done]
        before_transition { Faraday.get(url) }
      end
    RUBY
  end

  it "uses the last helper definition" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition :notify

        def notify
          Faraday.get(url)
        end

        def notify
        end
      end
    RUBY
  end

  ["def setup", "def self.setup"].each do |definition|
    it "excludes deferred helper definitions inside #{definition}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition :notify

          def notify
            Faraday.get(url)
            ^^^^^^^ External call (`Faraday`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
          end

          #{definition}
            def notify
            end
          end
        end
      RUBY
    end
  end

  it "does not treat similarly named namespaces or dynamic receivers as external constants" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        after_transition do
          Net::HTTPServer.call
          StripeBackup.call
          BeehiivMta::SendingDomainsBackup.call
          client::Faraday.get(url)
          client.notify
        end

        def notify
          Faraday.get(url)
        end
      end
    RUBY
  end

  [
    "**{if: :notify}",
    "**{**{unless: :notify}}",
    "if: :local, **{if: :notify}",
    "**{unless: -> { notify }}"
  ].each do |options|
    it "checks callback conditions in #{options}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition(:local, #{options})

          def notify
            Faraday.get(url)
            ^^^^^^^ #{message}
          end
        end
      RUBY
    end
  end

  ["**{if: :notify}, if: :local", "unless: :notify, **{unless: :local}"].each do |options|
    it "uses the last effective callback condition in #{options}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition(:local, #{options})

          def notify
            Faraday.get(url)
          end
        end
      RUBY
    end
  end

  [
    "Faraday.get(url) if false",
    "Faraday.get(url) if nil",
    "Faraday.get(url) unless true",
    "if true; nil; else; Faraday.get(url); end",
    "false && Faraday.get(url)",
    "true || Faraday.get(url)"
  ].each do |body|
    it "does not check unreachable callback branch #{body}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition { #{body} }
        end
      RUBY
    end
  end

  [
    "if true; state = other; end",
    "if false; nil; else; state = other; end",
    "true && (state = other)",
    "false || (state = other)"
  ].each do |body|
    it "invalidates the callback target after a reachable unconditional assignment in #{body}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition { |state| #{body}; state.notify }

          def notify
            Faraday.get(url)
          end
        end
      RUBY
    end
  end

  [
    "if false; def notify; end; end",
    "unless true; def notify; end; end",
    "false && (def notify; end)",
    "true || (def notify; end)"
  ].each do |definition|
    it "does not replace a reachable helper with #{definition}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition :notify

          def notify
            Faraday.get(url)
            ^^^^^^^ #{message}
          end

          #{definition}
        end
      RUBY
    end
  end

  ["-> { state_options transactional: false }", "proc { state_options transactional: false }",
    "Proc.new { state_options transactional: false }"].each do |deferred|
    it "ignores a deferred state_options declaration inside #{deferred}" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          DISABLE = #{deferred}
          before_transition { Faraday.get(url) }
                              ^^^^^^^ #{message}
        end
      RUBY
    end
  end

  it "keeps the last direct declaration eligible after a deferred declaration" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        DISABLE = -> { state_options transactional: true }
        state_options transactional: false
        before_transition { Faraday.get(url) }
      end
    RUBY
  end

  it "ignores configured suffixes on the constant's short name" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        after_transition do
          Stripe::SyncWorker.call
          Cloudflare::SyncJob.call
        end
      end
    RUBY
  end

  it "does not ignore suffixes on a parent namespace" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        after_transition do
          Stripe::SyncWorker::Client.call
          ^^^^^^^^^^^^^^^^^^^^^^^^^^ External call (`Stripe::SyncWorker::Client`) reached from `after_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
        end
      end
    RUBY
  end

  %i[
    perform_async perform_in perform_at perform_bulk perform_later deliver_later
    name class is_a? kind_of? === == != <= >= < > ancestors to_s inspect
  ].each do |method|
    it "ignores #{method} calls" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          after_transition { Faraday.#{method}(Object) }
        end
      RUBY
    end
  end

  context "with absolute configured prefixes" do
    let(:cop_options) do
      super().merge(
        "ExternalConstants" => ["::Net::HTTP"],
        "AdditionalExternalConstants" => ["::Stripe"]
      )
    end

    it "normalizes prefixes from both configuration lists" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true

          before_transition do
            ::Net::HTTP.get(url)
            ^^^^^^^^^^^ External call (`Net::HTTP`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
            Stripe::PaymentIntent.cancel(id)
            ^^^^^^^^^^^^^^^^^^^^^ External call (`Stripe::PaymentIntent`) reached from `before_transition` inside a `transactional: true` state holds the DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a background job, or run it before `transition_to`. #{outer_transaction_warning}
            Faraday.get(url)
          end
        end
      RUBY
    end
  end

  [":notify", '"notify"'].each do |method_name|
    it "resolves direct define_method(#{method_name}) helpers reached from a callback" do
      expect_offense(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition :notify

          define_method(#{method_name}) do
            Faraday.get(url)
            ^^^^^^^ #{message}
          end
        end
      RUBY
    end
  end

  it "keeps define_method bodies deferred until a callback reaches them" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition :local

        define_method(:unused) do
          Faraday.get(url)
        end

        def local
          true
        end
      end
    RUBY
  end

  it "respects later def overriding an earlier define_method" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition :notify

        define_method(:notify) { Faraday.get(url) }

        def notify
          true
        end
      end
    RUBY
  end

  it "checks omitted argument defaults inside define_method helpers" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        before_transition :notify

        define_method(:notify) do |response = Faraday.get(url)|
                                              ^^^^^^^ #{message}
          response
        end
      end
    RUBY
  end

  [
    "REGISTER = -> { before_transition { Faraday.get(url) } }",
    "REGISTER = proc { before_transition { Faraday.get(url) } }",
    "REGISTER = Proc.new { before_transition { Faraday.get(url) } }",
    "define_singleton_method(:register) { before_transition { Faraday.get(url) } }"
  ].each do |deferred_registration|
    it "skips hook registrations inside deferred body #{deferred_registration}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          #{deferred_registration}
        end
      RUBY
    end
  end

  it "inspects hook registrations inside an immediately invoked inline proc" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true
        -> { before_transition { Faraday.get(url) } }.call
                                 ^^^^^^^ #{message}
      end
    RUBY
  end

  it "tracks direct key writes to an options hash before state_options(**opts)" do
    expect_offense(<<~RUBY)
      class TransactionalState
        opts = {transactional: false}
        opts[:transactional] = true
        state_options(**opts)
        before_transition { Faraday.get(url) }
                            ^^^^^^^ #{message}
      end
    RUBY
  end

  it "respects direct false overwrites and mutations on an options hash before state_options(**opts)" do
    expect_no_offenses(<<~RUBY)
      class DisabledByBracket
        opts = {transactional: true}
        opts[:transactional] = false
        state_options(**opts)
        before_transition { Faraday.get(url) }
      end

      class DisabledByStore
        opts = {transactional: true}
        opts.store(:transactional, false)
        state_options(**opts)
        before_transition { Faraday.get(url) }
      end

      class MutatedByDelete
        opts = {transactional: true}
        opts.delete(:transactional)
        state_options(**opts)
        before_transition { Faraday.get(url) }
      end

      class WrittenAfterUse
        opts = {transactional: false}
        state_options(**opts)
        opts[:transactional] = true
        before_transition { Faraday.get(url) }
      end
    RUBY
  end

  it "preserves transactional: true when unrelated keys are written to opts" do
    expect_offense(<<~RUBY)
      class TransactionalState
        opts = {transactional: true}
        opts[:transitions_to] = %i[done]
        state_options(**opts)
        before_transition { Faraday.get(url) }
                            ^^^^^^^ #{message}
      end
    RUBY
  end

  it "stops checking later conditions and callbacks after a condition guaranteed to reject" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        before_transition :notify,
          if: [-> { Faraday.get(url); false }, -> { Stripe::PaymentIntent.cancel(id) }],
                    ^^^^^^^ #{message}
          unless: -> { CalCom::Client.call }

        def notify
          HTTParty.get(url)
        end
      end
    RUBY
  end

  it "skips the callback when an unless condition is guaranteed to be truthy" do
    expect_no_offenses(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        before_transition :notify, if: -> { true }, unless: -> { true }

        def notify
          Faraday.get(url)
        end
      end
    RUBY
  end

  it "still inspects the callback when a rejecting-looking proc can return early" do
    expect_offense(<<~RUBY)
      class TransactionalState
        state_options transactional: true

        before_transition :notify, if: -> { return true if force?; false }

        def notify
          Faraday.get(url)
          ^^^^^^^ #{message}
        end
      end
    RUBY
  end

  [
    "tap { state = other }",
    "state.then { state = other }",
    "state.yield_self { state = other }",
    "-> { state = other }.call"
  ].each do |rebind|
    it "propagates receiver reassignment out of unconditional yield #{rebind}" do
      expect_no_offenses(<<~RUBY)
        class TransactionalState
          state_options transactional: true
          before_transition { |state| #{rebind}; state&.notify }

          def notify
            Faraday.get(url)
          end
        end
      RUBY
    end
  end

  it "preserves the receiver when safe-navigation tap may not yield or shadows the receiver" do
    expect_offense(<<~RUBY)
      class SafeNavTap
        state_options transactional: true
        before_transition { |state| obj&.tap { state = other }; state&.notify }

        def notify
          Faraday.get(url)
          ^^^^^^^ #{message}
        end
      end

      class ShadowedTap
        state_options transactional: true
        before_transition { |state| tap { |state| state = other }; state&.notify }

        def notify
          Faraday.get(url)
          ^^^^^^^ #{message}
        end
      end
    RUBY
  end

  [
    [7.2, "7.2.3", true],
    [7.2, "7.2.2", false],
    [7.2, nil, false],
    ["7.2.0", "7.2.3", false],
    [7.2, "8.0.2", false]
  ].each do |target_version, locked_version, receives_target|
    context "with TargetRailsVersion #{target_version.inspect} and locked ActiveSupport #{locked_version.inspect}" do
      let(:config) do
        RuboCop::Config.new(
          "AllCops" => {"TargetRailsVersion" => target_version},
          "HasStateMachine/ExternalCallInTransaction" => cop_options
        )
      end

      before do
        versions = locked_version ? {"activesupport" => Gem::Version.new(locked_version)} : {}
        allow(config).to receive(:gem_versions_in_target).and_return(versions)
      end

      it "applies consistent negative-arity callback binding" do
        source = <<~RUBY
          class TransactionalState
            state_options transactional: true
            before_transition { |*extras, state| state&.notify }

            def notify
              Faraday.get(url)
            end
          end
        RUBY

        if receives_target
          expect_offense(source.sub("    Faraday.get(url)\n", "    Faraday.get(url)\n    ^^^^^^^ #{message}\n"))
        else
          expect_no_offenses(source)
        end
      end
    end
  end

  it "keeps transactional: true when a later state_options override is conditional" do
    expect_offense(<<~RUBY)
      class ConditionalOverride
        state_options transactional: true
        state_options transactional: false if disable_transactions?
        before_transition { Faraday.get(url) }
                            ^^^^^^^ #{message}
      end

      class BranchingTransactional
        if enable_transactions?
          state_options transactional: true
        else
          state_options transactional: false
        end
        before_transition { Faraday.get(url) }
                            ^^^^^^^ #{message}
      end
    RUBY
  end

  it "disables transactional checks when every execution path clears transactional" do
    expect_no_offenses(<<~RUBY)
      class BothBranchesDisable
        state_options transactional: true
        if mode_a?
          state_options transactional: false
        else
          state_options transactional: false
        end
        before_transition { Faraday.get(url) }
      end
    RUBY
  end
end
