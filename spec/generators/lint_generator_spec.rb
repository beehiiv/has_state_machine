# frozen_string_literal: true

require "tmpdir"
require "generators/has_state_machine/lint_generator"

RSpec.describe HasStateMachine::Generators::LintGenerator do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def run_generator(files, quiet = true)
    files.each { |name, content| File.write(File.join(@dir, name), content) }
    described_class.start(quiet ? ["--quiet"] : [], destination_root: @dir)
    files.keys.to_h { |name| [name, File.read(File.join(@dir, name))] }
  end

  it "adds the entry to an existing plugins list with its indentation" do
    result = run_generator(".rubocop.yml" => "plugins:\n    - rubocop-performance")

    expect(result[".rubocop.yml"]).to eq("plugins:\n    - has_state_machine\n    - rubocop-performance")
  end

  it "adds a plugins list when there is none" do
    result = run_generator(".standard.yml" => "ruby_version: 3.4")

    expect(result[".standard.yml"]).to eq("ruby_version: 3.4\n\nplugins:\n  - has_state_machine\n")
  end

  it "updates both files when a project has both" do
    result = run_generator(".standard.yml" => "", ".rubocop.yml" => "")

    expect(result.values).to all(include("- has_state_machine"))
  end

  it "does not add the entry twice" do
    config = "plugins:\n  - has_state_machine:\n      model_paths: [app/models/**/*.rb]\n"

    expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"]).to eq(config)
  end

  [
    "AllCops:\n  Exclude:\n    - has_state_machine.gemspec\n",
    "AllCops:\n  Exclude:\n    - has_state_machine\n",
    "other:\n  plugins:\n    - has_state_machine\n"
  ].each do |config|
    it "does not mistake #{config.inspect} for a top-level plugin entry" do
      expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"])
        .to eq("#{config}\nplugins:\n  - has_state_machine\n")
    end
  end

  it "compares complete names in the plugins list" do
    config = "plugins:\n  - has_state_machine.gemspec\n"

    expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"])
      .to eq("plugins:\n  - has_state_machine\n  - has_state_machine.gemspec\n")
  end

  it "does not mistake another plugin's configuration for a plugin entry" do
    config = "plugins:\n  - other:\n      exclude:\n        - has_state_machine\n"

    expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"])
      .to eq("plugins:\n  - has_state_machine\n  - other:\n      exclude:\n        - has_state_machine\n")
  end

  it "recognizes quoted plugin names" do
    config = "plugins:\n  - 'has_state_machine'\n"

    expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"]).to eq(config)
  end

  it "leaves an inline plugins list alone" do
    config = "plugins: [rubocop-performance]\n"

    expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"]).to eq(config)
  end

  ["--- {}\n", "{ruby_version: 3.4}\n", "[rubocop-performance]\n", "rubocop-performance\n"].each do |config|
    it "leaves the non-block-mapping root #{config.inspect} unchanged with manual instructions" do
      result = nil

      expect { result = run_generator({".standard.yml" => config, ".rubocop.yml" => ""}, false) }
        .to output(/skip.*\.standard\.yml.*add `has_state_machine`.*plugins.*by hand/).to_stdout
      expect(result[".standard.yml"]).to eq(config)
      expect(result[".rubocop.yml"]).to include("- has_state_machine")
    end
  end

  ['"plugins"', "'plugins'"].each do |key|
    it "leaves a list with the quoted key #{key} alone with manual instructions" do
      config = "#{key}:\n  - rubocop-performance\n"
      result = nil

      expect { result = run_generator({".rubocop.yml" => config}, false) }
        .to output(/skip.*\.rubocop\.yml.*add `has_state_machine`.*plugins.*by hand/).to_stdout
      expect(result[".rubocop.yml"]).to eq(config)
    end

    it "recognizes an existing plugin under the quoted key #{key}" do
      config = "#{key}:\n  - has_state_machine\n"

      expect(run_generator(".rubocop.yml" => config)[".rubocop.yml"]).to eq(config)
    end
  end

  it "skips an ERB template that is not plain YAML without aborting other files" do
    config = <<~YAML
      AllCops:
        Exclude:
      <% ["vendor/**/*"].each do |path| %>
          - <%= path %>
      <% end %>
    YAML
    result = nil

    expect { result = run_generator({".standard.yml" => "", ".rubocop.yml" => config}, false) }
      .to output(/skip.*\.rubocop\.yml.*add `has_state_machine`.*plugins.*by hand/).to_stdout
    expect(result[".rubocop.yml"]).to eq(config)
    expect(result[".standard.yml"]).to include("- has_state_machine")
  end

  it "does not create config files when neither exists" do
    run_generator({})

    expect(Dir.children(@dir)).to be_empty
  end
end
