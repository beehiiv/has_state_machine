# frozen_string_literal: true

require "rails_helper"
require "has_state_machine/isolator"

ActiveRecord::Migration.create_table :posts, force: true do |t|
  t.string :title
  t.string :status
end

RSpec.describe HasStateMachine::Isolator do
  let(:post) { Post.create!(title: "Draft post") }

  def build_state_class(transactional:, &on_before)
    Class.new(HasStateMachine::State) do
      state_options transactional: transactional

      def self.state
        "published".inquiry
      end

      before_transition(&on_before)
    end
  end

  it "materializes the transaction before before_transition when Isolator is enabled" do
    stub_const("Isolator", double(enabled?: true))

    materialized_in_before = nil
    events = []
    state_class = build_state_class(transactional: true) do
      events << :before_transition
      materialized_in_before = ActiveRecord::Base.connection.current_transaction.materialized?
    end
    state = state_class.new(post)

    subscriber = ->(_name, _start, _finish, _id, payload) do
      events << :transaction if payload[:sql].match?(/\A(BEGIN|SAVEPOINT)/i)
    end

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      state.perform_transactional_transition!
    end

    expect(materialized_in_before).to be true
    expect(events.first).to eq(:transaction)
  end

  it "leaves the transaction lazy before before_transition when Isolator is disabled" do
    stub_const("Isolator", double(enabled?: false))

    materialized_in_before = nil
    state_class = build_state_class(transactional: true) do
      materialized_in_before = ActiveRecord::Base.connection.current_transaction.materialized?
    end

    state_class.new(post).perform_transactional_transition!

    expect(materialized_in_before).to be false
  end

  it "does not open a transaction for non-transactional transitions" do
    stub_const("Isolator", double(enabled?: true))

    open_before = ActiveRecord::Base.connection.open_transactions
    open_in_before = nil
    state_class = build_state_class(transactional: false) do
      open_in_before = ActiveRecord::Base.connection.open_transactions
    end

    state_class.new(post).perform_transition!

    expect(open_in_before).to eq(open_before)
  end
end
