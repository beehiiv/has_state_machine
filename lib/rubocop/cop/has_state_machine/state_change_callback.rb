# frozen_string_literal: true

require "has_state_machine/lint/model_index"

module RuboCop
  module Cop
    module HasStateMachine
      class StateChangeCallback < Base
        MSG = "`%<callback>s` branches on `%<check>s`, but `has_state_machine` owns `%<attribute>s`. Move the side " \
          "effect to `%<hook>s` on the destination state, or to a concern or base class the states share."
        COMMIT_MSG = " Use the transition hook only for once-per-transition work on Rails >= 7.2; " \
          "keep a model commit callback for once-per-record work or commit timing on older Rails."

        HOOKS = {
          before_transition: %i[before_save before_update],
          after_transition: %i[after_save after_update],
          after_transition_commit: %i[after_commit after_save_commit after_update_commit]
        }.freeze
        RESTRICT_ON_SEND = HOOKS.values.flatten.freeze

        CHECK_PATTERNS = %w[
          saved_change_to_%s? saved_change_to_%s %s_previously_changed? will_save_change_to_%s? %s_changed?
        ].freeze
        GENERIC_CHECKS = %i[
          saved_change_to_attribute? saved_change_to_attribute attribute_previously_changed?
          will_save_change_to_attribute? attribute_changed?
        ].freeze

        # Busts RuboCop's result cache when a concern or parent class gains or loses a machine.
        def external_dependency_checksum
          index.checksum
        end

        def on_new_investigation
          super
          file = processed_source.file_path
          @attributes = file ? index.attributes_for(relative(file), processed_source.raw_source) : []
          @checks = @attributes.empty? ? nil : checks_for(@attributes)
          @definitions_by_scope = {}
        end

        def on_send(node)
          return unless @checks
          return unless node.receiver.nil? || node.receiver.self_type?
          return if excludes_update?(node)

          name, attribute = first_check(node)
          return unless name

          callback = node.method_name
          hook, = HOOKS.find { |_hook, callbacks| callbacks.include?(callback) }
          add_offense(
            node.loc.selector,
            message: format(MSG, callback: callback, check: name, attribute: attribute, hook: hook) +
              ((hook == :after_transition_commit) ? COMMIT_MSG : "")
          )
        end

        private

        def checks_for(attributes)
          attributes.each_with_object({}) do |attribute, checks|
            CHECK_PATTERNS.each { |pattern| checks[format(pattern, attribute).to_sym] = attribute }
          end
        end

        def excludes_update?(callback)
          # The commit aliases overwrite on: with fixed event lists that include update.
          return false unless callback.method?(:after_commit)

          on = option_values(callback, :on)
          on&.all?(&:sym_type?) && on.none? { |value| value.value == :update }
        end

        def first_check(callback)
          scope = callback.each_ancestor(:class, :module).first
          visited = Set.new

          sources = [
            [callback.arguments.reject(&:hash_type?) + [callback.block_node].compact, false, false],
            [option_values(callback, :if) || [], true, false],
            [option_values(callback, :unless) || [], true, true]
          ]

          sources.each do |values, predicate, inverted|
            values.each do |source|
              found = if source.sym_type?
                check_in_method(source.value, scope, visited, predicate: predicate, inverted: inverted)
              elsif source.type?(:block, :numblock) && source.body
                check_in(source.body, scope, visited, source, predicate: predicate, inverted: inverted)
              end
              return found if found
            end
          end
          nil
        end

        def option_values(callback, key)
          pairs = callback.arguments.select(&:hash_type?).flat_map(&:pairs)
            .select { |pair| pair.key.sym_type? && pair.key.value == key }
          return if pairs.empty?

          pairs.flat_map do |pair|
            pair.value.array_type? ? pair.value.values : [pair.value]
          end
        end

        def check_in(node, scope, visited, record_block = nil, predicate: false, inverted: false)
          node = node.children.last while predicate && node&.begin_type?
          return unless node

          if inverted
            return unless boolean_negation(node)

            ignored_negation = node
            node = node.receiver
          end

          node.each_node(:send, :csend) do |send|
            next unless model_receiver?(send, record_block)

            found = check_in_send(send, scope, visited, ignored_negation, predicate)
            return found if found
          end
          nil
        end

        def model_receiver?(send, record_block)
          receiver = send.receiver
          return true if receiver.nil? || receiver.self_type?
          return false unless receiver.lvar_type? && record_block&.type?(:block, :numblock)

          name = receiver.children.first
          parameter = if record_block.numblock_type?
            record_block.argument_list.first
          else
            record_block.arguments.children.first
          end
          return false unless parameter&.arg_type? && parameter.children.first == name
          return false if shadowed?(send, name, record_block)

          record_block.each_descendant(:lvasgn).none? do |assignment|
            assignment.children.first == name &&
              assignment.source_range.end_pos <= send.source_range.begin_pos &&
              !shadowed?(assignment, name, record_block)
          end
        end

        def shadowed?(node, name, record_block)
          node.each_ancestor(:block, :numblock).take_while { |block| !block.equal?(record_block) }.any? do |block|
            block.argument_list.any? { |argument| argument.children.first == name }
          end
        end

        def check_in_method(name, scope, visited, predicate: false, inverted: false)
          return [name, @checks[name]] if @checks.key?(name) && predicate && !inverted
          return unless scope && visited.add?([name, predicate, inverted])

          definition = definitions_in(scope)[name]
          definition&.body && check_in(definition.body, scope, visited, predicate: predicate, inverted: inverted)
        end

        def definitions_in(scope)
          @definitions_by_scope[scope] ||= scope.each_descendant(:def)
            .select { |definition| definition.each_ancestor(:class, :module, :sclass).first.equal?(scope) }
            .to_h { |definition| [definition.method_name, definition] }
        end

        def check_of(send)
          name = send.method_name
          return [name, @checks[name]] if @checks.key?(name)
          return unless GENERIC_CHECKS.include?(name)

          argument = send.first_argument
          attribute = argument.value.to_s if argument&.type?(:sym, :str)
          [name, attribute] if @attributes.include?(attribute)
        end

        def check_in_send(send, scope, visited, ignored_negation, predicate)
          expression = send
          negated = false
          until (negation = boolean_negation(expression.parent)).nil?
            expression = expression.parent
            negated = !negated if negation && !expression.equal?(ignored_negation)
          end

          predicate ||= controls_work?(expression)
          negated = !negated if inverted_guard?(expression.parent, expression)

          return check_in_method(send.method_name, scope, visited, predicate: predicate, inverted: true) if negated

          (check_of(send) if predicate) || check_in_method(send.method_name, scope, visited, predicate: predicate)
        end

        def boolean_negation(node)
          return false if node&.begin_type? && node.children.one?
          return unless node&.send_type?
          return true if node.method?(:!)
          return unless node.method?(:==)

          argument = node.first_argument
          argument.false_type? if argument&.boolean_type?
        end

        def controls_work?(expression)
          expression.each_ancestor.any? do |parent|
            (parent.type?(:and, :or) && short_circuit_guard?(parent, expression)) ||
              (parent.if_type? && parent.condition.each_node.include?(expression))
          end
        end

        def short_circuit_guard?(node, expression)
          operand = expression

          while (parent = operand.parent) && !parent.equal?(node)
            unless parent.type?(:begin, :and, :or)
              return false unless parent.type?(:send, :csend) && parent.receiver.equal?(operand)
            end

            operand = parent
          end

          return false unless node.lhs.equal?(operand)

          node = node.parent while node.parent&.type?(:begin, :and, :or)
          parent = node.parent
          parent&.type?(:def, :block, :numblock) || (parent&.if_type? && !parent.condition.equal?(node))
        end

        def inverted_guard?(parent, expression)
          return false unless parent&.if_type? && parent.condition.equal?(expression)

          if parent.unless?
            return false if parent.else_branch

            return parent.if_branch&.each_node(:return, :next, :break)&.none?
          end

          return false unless parent.modifier_form? && parent.if_branch&.type?(:return, :next)

          parent.if_branch.children.all? { |value| value.false_type? || value.nil_type? }
        end

        def index
          ::HasStateMachine::Lint::ModelIndex.for(root, Array(cop_config.fetch("ModelPaths")))
        end

        # Not ConfigFinder.project_root: that picks the topmost Gemfile, which is wrong in a monorepo.
        def root
          config.base_dir_for_path_parameters
        end

        def relative(file)
          File.expand_path(file).delete_prefix("#{root}/")
        end
      end
    end
  end
end
