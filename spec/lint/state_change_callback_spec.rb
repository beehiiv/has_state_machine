# frozen_string_literal: true

require "fileutils"
require "rubocop"
require "rubocop/rspec/cop_helper"
require "rubocop/rspec/expect_offense"
require "tmpdir"
require "rubocop/cop/has_state_machine/state_change_callback"

RSpec.describe RuboCop::Cop::HasStateMachine::StateChangeCallback do
  include CopHelper
  include RuboCop::RSpec::ExpectOffense

  subject(:cop) { described_class.new(config) }

  let(:root) { Dir.mktmpdir }
  let(:model_file) { File.join(root, "app/models/thing.rb") }
  let(:config) do
    RuboCop::Config.new(
      {"HasStateMachine/StateChangeCallback" => {"ModelPaths" => ["app/models/**/*.rb"]}},
      File.join(root, ".rubocop.yml")
    )
  end

  before do
    write("app/models/stateful_record.rb", <<~RUBY)
      class StatefulRecord < ApplicationRecord
        has_state_machine states: %i[draft live]
        has_state_machine states: %i[unset active], state_attribute: :marketing_status
      end
    RUBY
  end

  after { FileUtils.remove_entry(root) }

  def write(path, source)
    path = File.join(root, path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, source)
  end

  it "registers an offense for an after_commit lambda condition on the state column" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_commit :enqueue_work, if: -> { saved_change_to_status?(to: "completed") }
        ^^^^^^^^^^^^ `after_commit` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition_commit` on the destination state, or to a concern or base class the states share. Use the transition hook only for once-per-transition work on Rails >= 7.2; keep a model commit callback for once-per-record work or commit timing on older Rails.
      end
    RUBY
  end

  it "registers an offense for a symbol condition naming the check" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: :saved_change_to_status?
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "registers an offense for a guard inside the callback method" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_save :notify
        ^^^^^^^^^^ `after_save` branches on `status_previously_changed?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          return unless status_previously_changed?

          Notifier.call(self)
        end
      end
    RUBY
  end

  it "registers an offense for a check reached through a helper predicate" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_commit :notify, on: :update, if: :should_notify?
        ^^^^^^^^^^^^ `after_commit` branches on `saved_change_to_status`, but `has_state_machine` owns `status`. Move the side effect to `after_transition_commit` on the destination state, or to a concern or base class the states share. Use the transition hook only for once-per-transition work on Rails >= 7.2; keep a model commit callback for once-per-record work or commit timing on older Rails.

        def should_notify?
          live? && saved_change_to_status&.last == "live"
        end
      end
    RUBY
  end

  it "registers an offense for a callback declared on explicit self" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        self.after_update :notify, if: :saved_change_to_status?
             ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "does not follow a helper into a nested class's method of the same name" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: :should_notify?

        class Presenter
          def should_notify?
            saved_change_to_status?
          end
        end

        def should_notify?
          live?
        end
      end
    RUBY
  end

  it "follows the last definition of a redefined helper" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: :should_notify?

        def should_notify?
          saved_change_to_status?
        end

        def should_notify?
          live?
        end
      end
    RUBY
  end

  it "does not follow callback methods belonging to nested or singleton classes" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify

        class Presenter
          def notify
            Notifier.call(self) if saved_change_to_status?
          end
        end

        class << self
          def notify
            Notifier.call(self) if saved_change_to_status?
          end
        end

        def notify
          Notifier.call(self) if live?
        end
      end
    RUBY
  end

  it "registers an offense for a condition using the callback record parameter" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: ->(record) { record.saved_change_to_status? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "registers an offense for a block using the callback record parameter" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          Notifier.call(record) if record.saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not register an offense for a check on an unrelated record" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
          other = record.other
          Notifier.call(other) if other.saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not mistake a shadowed parameter for the callback record" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
          record.others.each do |record|
            Notifier.call(record) if record.saved_change_to_status?
          end
        end
      end
    RUBY
  end

  it "does not follow a reassigned callback record parameter" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
          record = record.other
          Notifier.call(record) if record.saved_change_to_status?
        end

        after_update :notify, if: ->(record) {
          record = record.other
          record.saved_change_to_status?
        }
      end
    RUBY
  end

  it "does not mistake a destructured parameter for the callback record" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
          record.others.each do |(record, metadata)|
            Notifier.call(record) if record.saved_change_to_status?
          end
        end
      end
    RUBY
  end

  it "does not confuse assignments to a destructured parameter with the callback record" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          record.others.each do |(record, metadata)|
            record = record.other
          end
          Notifier.call(record) if record.saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not follow a callback record reassigned inside a nested block" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
          record.others.each do |other|
            record = other
            Notifier.call(record) if record.saved_change_to_status?
          end
        end
      end
    RUBY
  end

  it "recognizes a callback record check before reassignment" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          Notifier.call(record) if record.saved_change_to_status?
          record = record.other
        end
      end
    RUBY
  end

  it "does not confuse assignments to a shadowed parameter with the callback record" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          record.others.each do |record|
            record = record.other
          end
          Notifier.call(record) if record.saved_change_to_status?
        end
      end
    RUBY
  end

  it "recognizes the callback record inside a nested block that does not shadow it" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do |record|
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          record.others.each do |other|
            Notifier.call(other) if record.saved_change_to_status?
          end
        end
      end
    RUBY
  end

  it "does not register an offense for a negated check on the callback record" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: ->(record) { !record.saved_change_to_status? }
      end
    RUBY
  end

  it "recognizes safe-navigation checks on the callback record" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: ->(record) { record&.saved_change_to_status? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
        after_update do |record|
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_attribute?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          Notifier.call(record) if record&.saved_change_to_attribute?(:status)
        end
      end
    RUBY
  end

  it "does not follow safe-navigation checks on unrelated or shadowed records" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: ->(record) { record.other&.saved_change_to_status? }
        after_update do |record|
          record.others.each do |record|
            Notifier.call(record) if record&.saved_change_to_status?
          end
        end
        after_update :notify, if: ->(record) { !record&.saved_change_to_status? }
      end
    RUBY
  end

  it "registers an offense for a check inside a callback block" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update_commit do
        ^^^^^^^^^^^^^^^^^^^ `after_update_commit` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition_commit` on the destination state, or to a concern or base class the states share. Use the transition hook only for once-per-transition work on Rails >= 7.2; keep a model commit callback for once-per-record work or commit timing on older Rails.
          Notifier.call(self) if saved_change_to_status?
        end
      end
    RUBY
  end

  it "registers an offense for a before_save on a pending state change" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        before_save :stamp_completed_at, if: :will_save_change_to_status?
        ^^^^^^^^^^^ `before_save` branches on `will_save_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `before_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "registers an offense for a second state machine's column" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_save :sync_marketing, if: -> { saved_change_to_marketing_status? }
        ^^^^^^^^^^ `after_save` branches on `saved_change_to_marketing_status?`, but `has_state_machine` owns `marketing_status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "registers an offense for the generic attribute form" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_save :notify, if: -> { saved_change_to_attribute?(:status) }
        ^^^^^^^^^^ `after_save` branches on `saved_change_to_attribute?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "registers an offense for an after_commit that also runs on update" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_commit :notify, on: %i[create update], if: :saved_change_to_status?
        ^^^^^^^^^^^^ `after_commit` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition_commit` on the destination state, or to a concern or base class the states share. Use the transition hook only for once-per-transition work on Rails >= 7.2; keep a model commit callback for once-per-record work or commit timing on older Rails.
      end
    RUBY
  end

  it "does not register an offense for a negated check" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache, if: -> { live? && !saved_change_to_status? }
      end
    RUBY
  end

  it "does not report checks compared with false or negated comparisons with true" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { saved_change_to_status? == false }
        after_update :notify, if: -> { !(saved_change_to_status? == true) }
        after_update :notify

        def notify
          Notifier.call(self) if saved_change_to_status? == false
        end
      end
    RUBY
  end

  it "reports checks compared with true" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { saved_change_to_status? == true }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "reports a false comparison inverted by an unless condition" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, unless: -> { saved_change_to_status? == false }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "does not register an offense for a negated helper predicate" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache, if: -> { !status_moved? }

        def status_moved?
          saved_change_to_status?
        end
      end
    RUBY
  end

  it "registers an offense for a negated helper that returns a negated check" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { !status_unchanged? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def status_unchanged?
          !saved_change_to_status?
        end
      end
    RUBY
  end

  it "registers an offense for a negated callback record helper that returns a negated check" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: ->(record) { !record.status_unchanged? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def status_unchanged?
          !saved_change_to_status?
        end
      end
    RUBY
  end

  it "registers an offense for a double-negated check" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { !!saved_change_to_status? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "does not register an offense for a guard that skips changes through a negated helper" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache

        def purge_cache
          return if !status_unchanged?

          Cache.purge(self)
        end

        def status_unchanged?
          !saved_change_to_status?
        end
      end
    RUBY
  end

  it "registers an offense for a double-negated helper predicate" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { !!status_moved? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def status_moved?
          saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not register an offense for a triple-negated check" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache, if: -> { !!!saved_change_to_status? }
      end
    RUBY
  end

  it "does not register an offense for an unless condition" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache, unless: :saved_change_to_status?
      end
    RUBY
  end

  it "registers an offense for an inverted unless condition" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, unless: -> { !saved_change_to_status? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "registers an offense for an inverted unless condition using the callback record" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, unless: ->(record) { !record.status_moved? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def status_moved?
          saved_change_to_status?
        end
      end
    RUBY
  end

  it "registers an offense for an inverted named unless predicate" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, unless: :status_unchanged?
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def status_unchanged?
          !saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not register an offense for positive or double-negated named unless predicates" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache, unless: :status_moved?
        after_update :purge_cache, unless: :status_changed?

        def status_moved?
          saved_change_to_status?
        end

        def status_changed?
          !!saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not register an offense for positive or double-negated unless checks" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache, unless: -> { saved_change_to_status? }
        after_update :purge_cache, unless: -> { !!saved_change_to_status? }
      end
    RUBY
  end

  it "does not register an offense for a guard that skips state changes" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_save :purge_cache

        def purge_cache
          return if saved_change_to_status?

          Cache.purge(self)
        end
      end
    RUBY
  end

  it "does not register an offense for a cache purge unless the status changed" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_save :purge_cache

        def purge_cache
          Cache.purge(self) unless saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not register an offense for a multiline unless guarding a cache purge" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_save :purge_cache

        def purge_cache
          unless saved_change_to_status?
            Cache.purge(self)
          end
        end
      end
    RUBY
  end

  it "registers an offense for returning unless the status changed" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          return unless saved_change_to_status?

          Notifier.call(self)
        end
      end
    RUBY
  end

  it "registers an offense for a multiline unless guard that returns before notifying" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          unless saved_change_to_status?
            return
          end

          Notifier.call(self)
        end
      end
    RUBY
  end

  it "registers an offense for an unless with a transition-side else branch" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          unless saved_change_to_status?
            Cache.purge(self)
          else
            Notifier.call(self)
          end
        end
      end
    RUBY
  end

  it "does not register an offense for a create-only after_commit" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_commit :announce, on: :create, if: :saved_change_to_status?
      end
    RUBY
  end

  it "does not register an offense for a column without a state machine" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :resync, if: :saved_change_to_name?
      end
    RUBY
  end

  it "does not register an offense in a file without a state machine" do
    expect_no_offenses(<<~RUBY, File.join(root, "app/models/other.rb"))
      class Other < ApplicationRecord
        after_commit :enqueue_work, if: :saved_change_to_status?
      end
    RUBY
  end

  it "recognizes the first numbered argument in callback conditions and blocks" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { _1.saved_change_to_status? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
        after_update do
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          Notifier.call(_1) if _1.saved_change_to_status?
        end
        after_update :notify, unless: -> { !_1.saved_change_to_status? }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "does not confuse other numbered arguments or nested numbered blocks with the callback record" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { _2.saved_change_to_status? }
        after_update do
          others.each do
            Notifier.call(_1) if _1.saved_change_to_status?
          end
        end
      end
    RUBY
  end

  it "skips explicit commit event lists without update" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_commit :audit_removal, on: :destroy, if: :saved_change_to_status?
        after_commit :audit, on: %i[create destroy], if: :saved_change_to_status?
      end
    RUBY
  end

  it "skips an explicitly empty after_commit event list" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_commit :notify, on: [], if: :saved_change_to_status?
      end
    RUBY
  end

  %w[after_update_commit after_save_commit].product([":create", "%i[create destroy]", "[]"]).each do |callback, events|
    it "uses #{callback}'s effective events instead of on: #{events}" do
      expect_offense(<<~RUBY, model_file, callback: callback)
        class Thing < StatefulRecord
          %{callback} :notify, on: #{events}, if: :saved_change_to_status?
          ^{callback} `#{callback}` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition_commit` on the destination state, or to a concern or base class the states share. Use the transition hook only for once-per-transition work on Rails >= 7.2; keep a model commit callback for once-per-record work or commit timing on older Rails.
        end
      RUBY
    end
  end

  it "does not apply commit event filtering to ordinary save callbacks" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, on: :create, if: :saved_change_to_status?
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "does not treat dirty checks read by callback work as conditions" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :reindex
        after_update do
          Rails.logger.info(saved_change_to_status?)
          SearchIndex.sync(self)
        end

        def reindex
          Rails.logger.info(saved_change_to_status?)
          SearchIndex.sync(self)
        end
      end
    RUBY
  end

  it "does not treat boolean expressions passed as data as guards" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do
          Rails.logger.info(saved_change_to_status? && live?)
          Rails.logger.info((saved_change_to_status? || live?))
          Rails.logger.info(live? && saved_change_to_status?)
          Rails.logger.info(saved_change_to_status? && live?) && Notifier.call(self)
          Rails.logger.info(saved_change_to_status? || live?) || Notifier.call(self)
          changed = saved_change_to_status? && live?
          Notifier.call(self, changed: saved_change_to_status? || live?)
        end
      end
    RUBY
  end

  it "recognizes short-circuit guards that control callback work" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          saved_change_to_status? && Notifier.call(self)
        end
        after_update :notify
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          (saved_change_to_status? && live?) && Notifier.call(self)
        end
      end
    RUBY
  end

  it "does not treat a check on the right of a short-circuit expression as guarding work" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update do
          live? && saved_change_to_status?
          live? || saved_change_to_status?
        end
      end
    RUBY
  end

  it "ignores empty grouped predicates" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { () }
        after_update :notify, unless: -> { () }
      end
    RUBY
  end

  it "unwraps nonempty grouped predicates to their final expression" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: -> { (live?; saved_change_to_status?) }
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
      end
    RUBY
  end

  it "checks only the returned expression of a straight-line predicate" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, if: :notify?
        after_update :notify, unless: :skip_notify?

        def notify?
          saved_change_to_status?
          live?
        end

        def skip_notify?
          !saved_change_to_status?
          archived?
        end
      end
    RUBY
  end

  it "recognizes the final negated expression in a multi-statement unless predicate" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify, unless: :status_unchanged?
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def status_unchanged?
          Rails.logger.info("checking status")
          !saved_change_to_status?
        end
      end
    RUBY
  end

  it "recognizes a negated early return guarding transition work" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          return if !saved_change_to_status?

          Notifier.call(self)
        end
      end
    RUBY
  end

  it "recognizes a negated helper in an early return guarding transition work" do
    expect_offense(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :notify
        ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_status?`, but `has_state_machine` owns `status`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.

        def notify
          return if !status_moved?

          Notifier.call(self)
        end

        def status_moved?
          saved_change_to_status?
        end
      end
    RUBY
  end

  it "does not report work skipped by a negated unless guard" do
    expect_no_offenses(<<~RUBY, model_file)
      class Thing < StatefulRecord
        after_update :purge_cache

        def purge_cache
          return unless !saved_change_to_status?

          Cache.purge(self)
        end
      end
    RUBY
  end

  context "when the machine comes from another file" do
    before do
      write("app/models/concerns/trackable.rb", <<~RUBY)
        module Trackable
          extend ActiveSupport::Concern

          included do
            has_state_machine states: %i[pending done], attribute: :phase
          end
        end
      RUBY
      write("app/models/concerns/searchable.rb", "module Searchable; end\n")
      write("app/models/order.rb", <<~RUBY)
        class Order < ApplicationRecord
          include Trackable
          include Searchable
        end
      RUBY
    end

    it "registers an offense in a model that includes a machine concern" do
      expect_offense(<<~RUBY, File.join(root, "app/models/order.rb"))
        class Order < ApplicationRecord
          include Trackable

          after_commit :ship, if: :saved_change_to_phase?
          ^^^^^^^^^^^^ `after_commit` branches on `saved_change_to_phase?`, but `has_state_machine` owns `phase`. Move the side effect to `after_transition_commit` on the destination state, or to a concern or base class the states share. Use the transition hook only for once-per-transition work on Rails >= 7.2; keep a model commit callback for once-per-record work or commit timing on older Rails.
        end
      RUBY
    end

    it "registers an offense in the concern that declares the machine" do
      expect_offense(<<~RUBY, File.join(root, "app/models/concerns/trackable.rb"))
        module Trackable
          extend ActiveSupport::Concern

          included do
            has_state_machine states: %i[pending done], attribute: :phase
            after_update :ship, if: :saved_change_to_phase?
            ^^^^^^^^^^^^ `after_update` branches on `saved_change_to_phase?`, but `has_state_machine` owns `phase`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
          end
        end
      RUBY
    end

    it "does not enroll a concern without a machine that a machine model includes" do
      expect_no_offenses(<<~RUBY, File.join(root, "app/models/concerns/searchable.rb"))
        module Searchable
          after_commit :reindex, if: :saved_change_to_status?
        end
      RUBY
    end

    it "reads a machine from an unsaved buffer" do
      expect_offense(<<~RUBY, File.join(root, "app/models/invoice.rb"))
        class Invoice < ApplicationRecord
          has_state_machine states: %i[open paid], state_attribute: "payment_state"

          after_save :receipt, if: :saved_change_to_payment_state?
          ^^^^^^^^^^ `after_save` branches on `saved_change_to_payment_state?`, but `has_state_machine` owns `payment_state`. Move the side effect to `after_transition` on the destination state, or to a concern or base class the states share.
        end
      RUBY
    end

    it "does not guess a column that is not a literal" do
      expect_no_offenses(<<~RUBY, File.join(root, "app/models/invoice.rb"))
        class Invoice < ApplicationRecord
          has_state_machine states: %i[open paid], state_attribute: COLUMN

          after_save :receipt, if: :saved_change_to_status?
        end
      RUBY
    end
  end
end
