$:.push File.expand_path("lib", __dir__)

# Maintain your gem's version:
require "has_state_machine/version"

# Describe your gem and declare its dependencies:
Gem::Specification.new do |spec|
  spec.name = "has_state_machine"
  spec.version = HasStateMachine::VERSION
  spec.authors = ["Benjamin Hargett", "Jake Hurd"]
  spec.email = ["hargettbenjamin@gmail.com", "jake.hurd@gmail.com"]
  spec.homepage = "https://www.github.com/encampment/has_state_machine"
  spec.summary = "Class based state machine for ActiveRecord models."
  spec.description = "HasStateMachine uses ruby classes to make creating a finite state machine in your ActiveRecord models a breeze."
  spec.license = "MIT"
  spec.metadata["default_lint_roller_plugin"] = "HasStateMachine::Lint::Plugin"

  spec.files = Dir["lib/**/*", "config/**/*", "MIT-LICENSE", "Rakefile", "README.md"]

  spec.required_ruby_version = ">= 2.5"

  spec.add_dependency "rails", ">= 5.2"

  spec.add_development_dependency "sqlite3", ">= 1.5"
  spec.add_development_dependency "nokogiri", "< 1.19"
  spec.add_development_dependency "pry"
  spec.add_development_dependency "pry-rails"
  spec.add_development_dependency "rubocop", "~> 1.74"
  spec.add_development_dependency "rubocop-performance"
  spec.add_development_dependency "standard", ">= 1.45"
  spec.add_development_dependency "parallel", "< 2.0"
  spec.add_development_dependency "appraisal"
  # Rails 6.1–7.2 pass quirks_mode, which JSON 3 removed.
  spec.add_development_dependency "json", "< 3.0"
  spec.add_development_dependency "rspec-rails", ">= 6.1"
  spec.add_development_dependency "ruby-lsp", ">= 0.18"
  spec.add_development_dependency "ruby-lsp-rails", ">= 0.3.17"
  spec.add_development_dependency "ruby-lsp-rspec"
  spec.add_development_dependency "base64"
  spec.add_development_dependency "bigdecimal"
  spec.add_development_dependency "drb"
  spec.add_development_dependency "mutex_m"
end
