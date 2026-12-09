# HasStateMachine

[![CI](https://github.com/beehiiv/has_state_machine/actions/workflows/ci.yml/badge.svg)](https://github.com/beehiiv/has_state_machine/actions/workflows/ci.yml)
[![Ruby Style Guide](https://img.shields.io/badge/code_style-rubocop-brightgreen.svg)](https://github.com/rubocop/rubocop)

HasStateMachine uses ruby classes to make creating a finite state machine for your ActiveRecord models a breeze.

## Contents

- [HasStateMachine](#hasstatemachine)
  - [Contents](#contents)
  - [Installation](#installation)
  - [Usage](#basic-usage)
    - [Basic Usage](#basic-usage)
    - [Validations & Error Handling](#validations-and-error-handling)
    - [Advanced Usage](#advanced-usage)
  - [Linting](#linting)
  - [Contributing](#contributing)
  - [License](#license)

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'has_state_machine'
```

And then execute:

```bash
$ bundle
```

Or install it yourself as:

```bash
$ gem install has_state_machine
```

## Basic Usage

You must first use the `has_state_machine` macro to define your state machine at
a high level. This includes defining the possible states for your object as well
as some optional configuration should you want to change the default behavior of
the state machine (more on this later).

```ruby
# By default, it is assumed that the "state" of the object is
# stored in a string column named "status".
class Post < ApplicationRecord
  has_state_machine states: %i[draft published archived]
end
```

Now you must define the classes for the states in your state machine. By default,
`HasStateMachine` assumes that these will be under the `Workflow` namespace following
the pattern of `Workflow::#{ObjectClass}::#{State}`. The state classes must inherit
from `HasStateMachine::State`.

```ruby
module Workflow
  class Post::Draft < HasStateMachine::State
    # Define the possible transitions from the "draft" state
    state_options transitions_to: %i[published archived]
  end
end

module Workflow
  class Post::Published < HasStateMachine::State
    state_options transitions_to: %i[archived]

    # Custom validations can be added to the state to ensure a transition is "valid"
    validate :title_exists?

    def title_exists?
      return if object.title.present?

      # Errors get added to the ActiveRecord object
      errors.add(:title, "can't be blank")
    end
  end
end

module Workflow
  class Post::Archived < HasStateMachine::State
    # There are callbacks for running logic before and after
    # a transition occurs.
    before_transition do
      Rails.logger.info "== Post is being archived ==\n"
    end

    after_transition do
      Rails.logger.info "== Post has been archived ==\n"

      # `state` and `previous_state` return ActiveSupport::StringInquirer
      # (or nil for `previous_state` when absent), so both string comparisons
      # and predicate inquiries like `previous_state&.published?` work.
      Rails.logger.info "== Transitioned from #{previous_state} ==\n" if previous_state&.published?
    end

    # after_transition_commit runs only once the transition has been
    # committed to the database: after the OUTERMOST database transaction
    # commits, or immediately after the transition when no transaction is
    # open. It never runs if the transition or a surrounding transaction
    # rolls back. (Requires Rails 7.2+; see Advanced Usage below.)
    after_transition_commit do
      MyJob.perform_later(object)
    end
  end
end
```

Some examples:

```ruby
post = Post.create(status: "draft")

post.status.transition_to(:published) # => false
post.status                           # => "draft"

post.title = "Foobar"
post.status.transition_to(:published) # => true
post.status                           # => "published"

post.status.transition_to(:archived)
# == Post is being archived ==
# == Post has been archived ==
# == Transitioned from published ==
# => true
```

If you'd like to check that an object can be transitioned into a new state, use the `can_transition?` method. This checks to see if the provided argument is in the `transitions_to` array defined on the object's current state. (This does not run any validations that may be defined on the new state)

Example:
```ruby
post = Post.create(status: "draft")

post.status.can_transition?(:published) # => true
post.status.can_transition?(:other_state) # => false
```

### Validations and Error Handling

You can define custom validations on a given state to determine whether an object in that state or a transition to that state is valid.

By default, validations defined on the state will be run as part of the object validations if the object is in that state.

```ruby
post = Post.create(status: "published", title: "Title")

post.valid?
# => true

post.title = nil
post.valid?
# => false
```

If you wish to change this behavior and not have the state validations run on the object, you can specify that with the `state_validations_on_object` option when defining your state machine.

```ruby
class Post < ApplicationRecord
  has_state_machine states: %i[draft published, archived], state_validations_on_object: false
end

post = Post.create(status: "published", title: "Title")

post.valid?
# => true

post.title = nil
post.valid?
# => true
```

By default, when attempting to transition an object to another state, it checks:
  * Validations defined on the object
  * That the new state is one of the allowed transitions from the current state
  * Any validations defined on the new state

If any are found to be invalid, the transition will fail. Any errors from validations on the new state will be added to the object.

```ruby
post = Post.create(status: "draft")

post.title = nil
post.status.transition_to(:published)
# => false

post.errors.full_messages
# => ["Title can't be blank"]
```

If you wish to bypass this behavior and skip validations during a transition, you can do that:

```ruby
post = Post.create(status: "draft")

post.title = nil
post.status.transition_to(:published, skip_validations: true)
# => true
```

### Advanced Usage

#### Multiple State Machines

Call `has_state_machine` once per state column to give a model independent workflows:

```ruby
class Post < ApplicationRecord
  has_state_machine states: %i[draft published archived]
  has_state_machine states: %i[available removing removed],
    state_attribute: :deletion_state,
    workflow_namespace: "Workflow::PostDeletion",
    prefix: :deletion
end

post.status.transition_to(:published)
post.deletion_state.transition_to(:removing)

Post.deletion_removing # Scope on deletion_state
post.deletion_removing? # Predicate on deletion_state
```

Each machine needs its own state column and workflow namespace, with state classes
inheriting from `HasStateMachine::State`. Each column defaults to its machine's
first state. Transitions update their own column, and model validations run the
state validations of every machine unless disabled with
`state_validations_on_object: false` or `skip_state_validations`.

Use `prefix:` and/or `suffix:` to distinguish generated scopes and predicates:

| Options for `deletion_state` | Scope | Predicate |
| --- | --- | --- |
| `prefix: true` | `deletion_state_removing` | `deletion_state_removing?` |
| `prefix: :deletion` | `deletion_removing` | `deletion_removing?` |
| `suffix: true` | `removing_deletion_state` | `removing_deletion_state?` |
| `suffix: "deletion"` | `removing_deletion` | `removing_deletion?` |
| `prefix: :deletion, suffix: :workflow` | `deletion_removing_workflow` | `deletion_removing_workflow?` |

Both options accept `true` (use the state attribute), a string or symbol (use a
custom name), or `false`/`nil` (omit the affix). `scopes: false` disables scopes
while retaining predicates. Additional machines raise `ArgumentError` if their
generated helpers collide with existing methods or their namespace matches
another machine's. An omitted or blank namespace defaults to
`Workflow::<ModelClass>`.

The first machine remains the primary machine for `workflow_states`,
`state_attribute`, `workflow_namespace`, and `state_validations_on_object?`.
Subclasses inherit all machine definitions and may add their own.

For 1.x compatibility, redeclaring the same state attribute replaces its
configuration in place. This supports concern and subclass overrides of namespace
or state-validation settings. It does **not** regenerate the original default,
inclusion validation, scopes, or predicates, so keep the states and helper-naming
options consistent across redeclarations.

#### Transactional Transitions

There may be a situation where you want to manually rollback a state change in one of the provided transition callbacks. To do this, add the `transactional: true` option to the `state_options` declaration. This results in the transition being wrapped in a transaction. You can then use the `rollback_transition` method in your callback when you want to trigger a rollback of the transaction. This will allow you to prevent the transition from persisting if something further down the line fails.

```ruby
module Workflow
  class Post::Archived < HasStateMachine::State
    state_options transactional: true

    after_transition do
      rollback_transition unless notified_watchers?
    end

    after_transition_commit do
      enqueue_external_work
    end

    private

    def enqueue_external_work
      # Any work you want to happen only after the transition is committed.
      # Enqueuing a job, calling an external API, sending a webhook, etc.
    end

    def notified_watchers?
      # Any dependent work that you want to run that should play a part in determining
      # whether the transition was successful or not and needs to be rolled back.
    end
  end
end
```

#### `after_transition_commit` Semantics

`after_transition_commit` callbacks run after the outermost database transaction commits. In detail:

- If no transaction is open when `transition_to` is called, they run immediately after the transition commits.
- If the transition happens inside an open transaction — an app-level `ActiveRecord::Base.transaction`, or a nested transition triggered from another state's `before_transition`/`after_transition` — they are deferred until that outermost transaction commits, however deeply nested, including through `requires_new` savepoints and `joinable: false` blocks.
- They never run if the transition fails, if `rollback_transition` is raised, or if a surrounding transaction rolls back after the transition. Multiple transitions inside one transaction each fire their callbacks after commit, in transition order.

This makes `after_transition_commit` the safe place to enqueue background jobs, call external APIs, etc.: the work only happens once the new state is actually visible to other database connections.

**Note on Rails versions:** deferral to an outer transaction requires Rails 7.2+. On older Rails versions the callbacks fire as soon as the transition itself completes, which may be inside an uncommitted outer transaction.

**Footgun: `ActiveRecord.after_all_transactions_commit`** does not work as a substitute inside `before_transition`/`after_transition`. Rails skips non-joinable transactions when deciding whether any transaction is open, and transactional transitions run inside the gem's own non-joinable transaction — so the block yields *immediately*, while the transition is still uncommitted. Use `after_transition_commit` instead.

#### Transient Transition Variables

Sometimes you may may want to pass additional arguments to a state transition for additional context in your transition callbacks. To do this, add the `transients` option to the `state_options` declaration. This allows you to define any additional attributes you want to be able to pass along during a state transition to that state.

```ruby
module Workflow
  class Post::Archived < HasStateMachine::State
    state_options transients: %i[user]

    after_transition do
      puts "== Post archived by #{user.name} =="
    end
  end
end

current_user = User.create(name: "John Doe")
post = Post.create(status: "published")

post.status.transition_to(:archived, user: current_user)
# == Post archived by John Doe ==
# => true
```

## Linting

`has_state_machine` includes a RuboCop and Standard plugin with two cops.

`HasStateMachine/StateChangeCallback` finds model callbacks that react to a
change of a state column, such as `after_commit :notify, if: :saved_change_to_status?`.
Put these side effects in `before_transition`, `after_transition`, or
`after_transition_commit` on the destination state.

For commit callbacks, it suggests `after_transition_commit` only for once-per-transition
work on Rails 7.2+; keep a model commit callback for once-per-record work or
older-Rails commit timing.

`HasStateMachine/ExternalCallInTransaction` flags synchronous HTTP-client calls
reached from `before_transition` and `after_transition` on `transactional: true`
states. It scans all Ruby files. By default it treats eight clients as external:
`Net::HTTP`, `HTTParty`, `Faraday`, `HTTPX`, `RestClient`, `Excon`, `Typhoeus`,
and `OpenURI`.

On Rails < 7.2, `after_transition_commit` can still run inside an open outer
transaction; enqueue the call or run it outside that transaction.

RuboCop options:

- `AdditionalExternalConstants` — extra constant prefixes (for example `Stripe`)
- `ExternalConstants` — replaces the default client list
- `IgnoredSuffixes` — skip constants ending in these suffixes (default `Worker`, `Job`)

Standard plugin options use the same names in snake_case:
`additional_external_constants`, `external_constants`, and `ignored_suffixes`.

`ExternalCallInTransaction` ships as a pending cop so upgrading does not start
failing CI. Opt in with `rubocop --enable-pending-cops`, or enable it in
`.rubocop.yml`:

```yaml
HasStateMachine/ExternalCallInTransaction:
  Enabled: true
```

Standard users opt in with `standardrb --enable-pending-cops`.

### Setup

Run the generator:

```sh
bin/rails generate has_state_machine:lint
```

Or add the plugin to `.rubocop.yml` or `.standard.yml`:

```yaml
plugins:
  - has_state_machine
```

RuboCop 1.72 or later is necessary.

On Ruby 3.1 and 3.2, also add Prism explicitly to your application's Gemfile:

```ruby
group :development do
  gem 'prism', require: false
end
```

Run `bundle install` after adding it. Prism is not bundled with these Ruby
versions and is required when the lint plugin loads.

Before downgrading to a gem version without the plugin, remove entries added by
the generator:

```sh
bin/rails destroy has_state_machine:lint
```

### Concerns and parent classes

The cop reads the files in `app/models` to find machines declared in concerns
and parent classes. Add other folders with `model_paths`:

```yaml
plugins:
  - has_state_machine:
      model_paths:
        - app/models/**/*.rb
        - lib/models/**/*.rb
```

The cop skips a column that is not a symbol or string literal.

### Isolator integration

If your test suite uses [Isolator](https://github.com/palkan/isolator), require the
optional integration in your test helper (do not load it in production):

```ruby
require "has_state_machine/isolator"
```

This materializes the database transaction before `before_transition` callbacks run
when Isolator is enabled, so HTTP calls made before the first SQL query are caught.

## Contributing

Anyone is encouraged to help improve this project. Here are a few ways you can help:

- [Report bugs](https://github.com/encampment/has_state_machine/issues)
- Fix bugs and [submit pull requests](https://github.com/encampment/has_state_machine/pulls)
- Write, clarify, or fix documentation
- Suggest or add new features

To get started with development:

```
git clone https://github.com/encampment/has_state_machine.git
cd has_state_machine
bundle install
bundle exec rake test
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
