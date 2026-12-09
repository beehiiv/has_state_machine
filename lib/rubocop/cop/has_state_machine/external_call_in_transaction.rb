# frozen_string_literal: true

require "set"

module RuboCop
  module Cop
    module HasStateMachine
      class ExternalCallInTransaction < Base
        MSG = "External call (`%<const>s`) reached from `%<hook>s` inside a `transactional: true` state holds the " \
          "DB connection and row locks during network I/O. Move it to `after_transition_commit`, enqueue a " \
          "background job, or run it before `transition_to`. On Rails < 7.2, `after_transition_commit` can run " \
          "inside an open outer transaction; enqueue the call or run it outside that transaction."

        RESTRICT_ON_SEND = %i[before_transition after_transition].freeze

        IGNORED_METHODS = %i[
          perform_async perform_in perform_at perform_bulk perform_later deliver_later
          name class is_a? kind_of? === == != <= >= < > ancestors to_s inspect
        ].freeze

        UNCONDITIONAL_YIELD_METHODS = %i[tap then yield_self].freeze

        MUTATING_HASH_METHODS = %i[
          merge! update replace delete delete_if keep_if clear compact! transform_keys! transform_values!
        ].freeze

        def on_new_investigation
          super
          @definitions_by_scope = {}.compare_by_identity
          @transactional_by_scope = {}.compare_by_identity
        end

        def on_send(node)
          return unless node.receiver.nil? || node.receiver.self_type?
          return if deferred_body?(node) || statically_unreachable?(node)

          scope = enclosing_scope(node)
          return unless scope && transactional_scope?(scope)

          hook = node.method_name
          visited = Set.new

          rejected = callback_conditions(node).any? do |kind, source|
            inspect_callback_source(source, scope, visited, hook)
            rejects_callback?(kind, source)
          end
          return if rejected

          callback_targets(node).each do |source|
            inspect_callback_source(source, scope, visited, hook)
          end
        end

        private

        def inspect_callback_source(source, scope, visited, hook)
          if source.sym_type?
            check_in_method(source.value, scope, visited, hook)
          elsif source.any_block_type?
            check_in_callback(source, scope, visited, hook)
          end
        end

        def enclosing_scope(node)
          node.each_ancestor(:class, :module, :sclass).first
        end

        def transactional_scope?(scope)
          return @transactional_by_scope[scope] if @transactional_by_scope.key?(scope)

          @transactional_by_scope[scope] = transactional_state(scope.body, scope, false)
        end

        def transactional_state(node, scope, current)
          return current unless node
          return current if node.type?(:class, :module, :sclass, :def, :defs)
          return current if node.any_block_type? && deferred_block?(node)

          if node.if_type?
            current = transactional_state(node.condition, scope, current)
            truth = literal_truthiness(node.condition)
            return transactional_state(node.children[truth ? 1 : 2], scope, current) unless truth.nil?

            return transactional_state(node.if_branch, scope, current) ||
                transactional_state(node.else_branch, scope, current)
          elsif node.case_type?
            current = transactional_state(node.condition, scope, current)
            branches = node.when_branches.map(&:body) << node.else_branch
            return branches.any? { |branch| transactional_state(branch, scope, current) }
          elsif node.rescue_type?
            body_state = transactional_state(node.body, scope, current)
            rescue_state = node.resbody_branches.any? { |branch| transactional_state(branch.body, scope, current) }
            else_state = node.else_branch ? transactional_state(node.else_branch, scope, body_state) : body_state
            return else_state || rescue_state
          elsif node.type?(:and, :or)
            current = transactional_state(node.children.first, scope, current)
            truth = literal_truthiness(node.children.first)
            return current if truth == node.or_type?

            branch = transactional_state(node.children.last, scope, current)
            return branch unless truth.nil?

            return current || branch
          end

          if node.send_type? && node.method?(:state_options) && (node.receiver.nil? || node.receiver.self_type?)
            return transactional_option?(node)
          end

          if node.any_block_type?
            current = transactional_state(node.send_node, scope, current)
            branch = transactional_state(node.body, scope, current)
            return unconditional_yield?(node) ? branch : (current || branch)
          end

          node.each_child_node { |child| current = transactional_state(child, scope, current) }
          current
        end

        def transactional_option?(declaration)
          entries = declaration.arguments.select(&:hash_type?).flat_map { |hash| literal_entries(hash) }
          option = entries.reverse.find { |entry| entry.nil? || entry.first == :transactional }
          option ? option.last.true_type? : false
        end

        def literal_entries(hash, seen = Set.new)
          hash.children.flat_map do |entry|
            if entry.pair_type?
              entry.key.sym_type? ? [[entry.key.value, entry.value]] : []
            elsif entry.kwsplat_type?
              expand_kwsplat(entry.children.first, seen)
            else
              []
            end
          end
        end

        def expand_kwsplat(node, seen)
          return literal_entries(node, seen) if node&.hash_type?
          return [nil] unless node&.lvar_type?

          var_name = node.children.first
          scope = local_scope(node)
          assignment = scope&.each_descendant(:lvasgn)&.reverse_each&.find do |candidate|
            candidate.name == var_name && candidate.source_range.end_pos <= node.source_range.begin_pos &&
              local_scope(candidate).equal?(scope) && !statically_unreachable?(candidate)
          end
          return [nil] unless assignment && seen.add?(assignment)
          return [nil] if conditional_in_scope?(assignment, scope)

          expand_kwsplat(assignment.children.last, seen) +
            hash_mutations_between(var_name, assignment.source_range.end_pos, node.source_range.begin_pos, scope)
        end

        def hash_mutations_between(var_name, start_pos, end_pos, scope)
          scope.each_descendant(:send).filter_map do |send|
            next unless send.receiver&.lvar_type? && send.receiver.children.first == var_name
            next unless send.source_range.begin_pos >= start_pos && send.source_range.end_pos <= end_pos
            next if statically_unreachable?(send) || deferred_body_in_scope?(send, scope)

            if (send.method?(:[]=) || send.method?(:store)) && send.arguments.size == 2
              if local_scope(send).equal?(scope) && !conditional_in_scope?(send, scope) &&
                  send.first_argument.sym_type?
                [send.first_argument.value, send.arguments[1]]
              else
                :unknown
              end
            elsif MUTATING_HASH_METHODS.include?(send.method_name)
              :unknown
            end
          end.map { |entry| (entry == :unknown) ? nil : entry }
        end

        def conditional_in_scope?(node, scope)
          node.each_ancestor.take_while { |ancestor| !ancestor.equal?(scope) }
            .any? { |ancestor| ancestor.type?(:if, :case, :and, :or, :while, :until, :rescue) }
        end

        def deferred_body_in_scope?(node, scope)
          node.each_ancestor.take_while { |ancestor| !ancestor.equal?(scope) }
            .any? { |ancestor| ancestor.any_block_type? && deferred_block?(ancestor) }
        end

        def local_scope(node)
          node.each_ancestor.find do |ancestor|
            ancestor.type?(:class, :module, :sclass, :def, :defs) || ancestor.any_block_type?
          end
        end

        def statically_unreachable?(node)
          child = node
          node.each_ancestor.any? do |ancestor|
            unreachable = if ancestor.if_type? && !child.equal?(ancestor.condition)
              truth = literal_truthiness(ancestor.condition)
              !truth.nil? && !child.equal?(ancestor.children[truth ? 1 : 2])
            elsif ancestor.type?(:and, :or) && child.equal?(ancestor.children.last)
              truth = literal_truthiness(ancestor.children.first)
              truth == ancestor.or_type?
            end
            child = ancestor
            unreachable
          end
        end

        def literal_truthiness(node)
          return true if node.true_type?
          return false if node.false_type? || node.nil_type?

          nil
        end

        def callback_conditions(callback)
          options = callback.arguments.select(&:hash_type?).flat_map { |hash| literal_entries(hash) }
            .each_with_object({}) do |entry, values|
              values[entry.first] = entry.last if entry
            end
          %i[if unless].flat_map do |key|
            next [] unless options.key?(key)

            value = options[key]
            values = value.array_type? ? value.values : [value]
            values.map { |source| [key, unwrap_callback_source(source)] }
          end
        end

        def callback_targets(callback)
          positional = callback.arguments.reject(&:hash_type?)
          [*positional, callback.block_node].compact.map { |source| unwrap_callback_source(source) }
        end

        def unwrap_callback_source(source)
          operand = source.children.first if source.block_pass_type?
          (operand&.any_block_type? && inline_proc?(operand)) ? operand : source
        end

        def rejects_callback?(kind, source)
          truth = guaranteed_condition_truthiness(source)
          return false if truth.nil?

          (kind == :if) ? !truth : truth
        end

        def guaranteed_condition_truthiness(source)
          return unless source.any_block_type? && inline_proc?(source)

          body = source.body
          return false unless body
          return if body.each_node(:return, :next, :break).any?

          last_expression = body.begin_type? ? body.children.last : body
          literal_truthiness(last_expression)
        end

        def inline_proc?(block)
          send = block.send_node
          block.lambda? || (send.receiver.nil? && send.method?(:proc)) ||
            (send.receiver&.const_type? && send.receiver.const_name == "Proc" && send.method?(:new))
        end

        def deferred_block?(block)
          (inline_proc?(block) && !invoked_proc?(block)) ||
            block.send_node.method?(:define_method) || block.send_node.method?(:define_singleton_method)
        end

        def deferred_body?(node)
          node.each_ancestor.any? { |ancestor| ancestor.any_block_type? && deferred_block?(ancestor) }
        end

        def invoked_proc?(block)
          parent = block.parent
          parent&.type?(:send, :csend) && parent.receiver.equal?(block) &&
            %i[call [] yield].include?(parent.method_name)
        end

        def unconditional_yield?(block)
          return false if block.body&.each_node(:return, :next, :break)&.any?
          return true if invoked_proc?(block) && block.parent.send_type?

          send = block.send_node
          send.send_type? && UNCONDITIONAL_YIELD_METHODS.include?(send.method_name)
        end

        def check_in_callback(block, scope, visited, hook)
          receiver = callback_receiver(block)
          if block.block_type?
            omitted_defaults(block, Array.new(callback_argument_count(block), block)).each do |argument|
              receiver = check_in(argument.children.last, scope, visited, hook, receiver)
            end
          end
          check_in(block.body, scope, visited, hook, receiver)
        end

        def callback_receiver(block)
          return if callback_argument_count(block).zero?
          return :_1 if block.numblock_type?
          return :it if block.type?(:itblock)

          defaults = omitted_defaults(block, Array.new(callback_argument_count(block), block))
          argument = block.arguments.children.find do |parameter|
            parameter.type?(:arg, :optarg, :mlhs) && !defaults.include?(parameter)
          end
          argument.name if argument&.type?(:arg, :optarg)
        end

        def callback_argument_count(block)
          return block.children[1] if block.numblock_type?
          return 1 if block.type?(:itblock)

          parameters = block.arguments.children
          required_keywords = parameters.any?(&:kwarg_type?)
          required = parameters.count { |parameter| parameter.type?(:arg, :mlhs) } + (required_keywords ? 1 : 0)
          optional = parameters.any?(&:restarg_type?) ||
            (block.lambda? && parameters.any? do |parameter|
              parameter.optarg_type? || (parameter.kwoptarg_type? && !required_keywords)
            end)
          arity = optional ? -required - 1 : required

          case arity
          when 1 then 1
          when -2 then negative_arity_receives_target? ? 1 : 0
          when 2 then 2
          else 0
          end
        end

        def target_rails_version
          target = config.for_all_cops["TargetRailsVersion"]
          locked = config.gem_versions_in_target&.fetch("activesupport", nil)
          locked_version = Gem::Version.new(locked.to_s) if locked
          return locked_version unless target

          target_version = Gem::Version.new(target.to_s)
          # A bare `7.2` target means 7.2.0, below the 7.2.3 negative-arity backport, so
          # use the locked patch version when it shares the target's major.minor.
          if target_version.segments.size <= 2 && locked_version &&
              locked_version.segments.first(2) == target_version.segments.first(2)
            return locked_version
          end

          target_version
        end

        def negative_arity_receives_target?
          version = target_rails_version
          return true unless version

          # Negative-arity target binding was backported in Rails 7.2.3 and 8.0.2.
          version >= Gem::Version.new("8.0.2") ||
            (version >= Gem::Version.new("7.2.3") && version < Gem::Version.new("8.0"))
        end

        def check_in(node, scope, visited, hook, receiver = nil)
          return receiver unless node
          return check_in_block(node, scope, visited, hook, receiver) if node.any_block_type?
          return receiver if node.or_asgn_type? && node.children.first.lvasgn_type? &&
            node.children.first.name == receiver

          if node.if_type?
            receiver = check_in(node.condition, scope, visited, hook, receiver)
            truth = literal_truthiness(node.condition)
            unless truth.nil?
              return check_in(node.children[truth ? 1 : 2], scope, visited, hook, receiver)
            end

            return [node.if_branch, node.else_branch].filter_map do |branch|
              check_in(branch, scope, visited, hook, receiver)
            end.first
          elsif node.type?(:and, :or)
            receiver = check_in(node.children.first, scope, visited, hook, receiver)
            truth = literal_truthiness(node.children.first)
            return receiver if truth == node.or_type?

            branch_receiver = check_in(node.children.last, scope, visited, hook, receiver)
            return branch_receiver unless truth.nil?

            return receiver || branch_receiver
          end

          if node.type?(:send, :csend)
            if node.receiver&.const_type?
              report_if_external(node, hook)
            elsif node.receiver.nil? || node.receiver.self_type? ||
                (node.receiver.lvar_type? && node.receiver.children.first == receiver)
              check_in_method(node.method_name, scope, visited, hook, node.arguments)
            end
          end

          node.each_child_node { |child| receiver = check_in(child, scope, visited, hook, receiver) }
          (node.lvasgn_type? && node.children.first == receiver) ? nil : receiver
        end

        def check_in_block(block, scope, visited, hook, receiver)
          receiver = check_in(block.send_node, scope, visited, hook, receiver)
          return receiver if deferred_block?(block)

          shadows_receiver = if block.block_type?
            block.arguments.each_node.any? { |argument| argument.is_a?(AST::ArgNode) && argument.name == receiver }
          else
            callback_receiver(block) == receiver
          end
          nested_receiver = shadows_receiver ? nil : receiver
          if block.block_type?
            nested_receiver = check_in(block.arguments, scope, visited, hook, nested_receiver)
          end
          nested_receiver = check_in(block.body, scope, visited, hook, nested_receiver)
          return receiver if shadows_receiver

          unconditional_yield?(block) ? nested_receiver : (receiver || nested_receiver)
        end

        def check_in_method(name, scope, visited, hook, arguments = [])
          definition = definitions_in(scope)[name]
          return unless definition

          defaults = omitted_defaults(definition, arguments)
          return unless visited.add?([name, defaults])

          defaults.each { |argument| check_in(argument.children.last, scope, visited, hook) }
          check_in(definition.body, scope, visited, hook)
        end

        def omitted_defaults(definition, arguments)
          return [] unless definition.def_type? || definition.block_type?

          parameters = definition.arguments.children
          has_keywords = parameters.any? { |parameter| parameter.type?(:kwarg, :kwoptarg, :kwrestarg) }
          keywords = arguments.last if has_keywords && arguments.last&.hash_type? && !arguments.last.braces?
          positionals = expand_positionals(arguments.reject do |argument|
            argument.equal?(keywords) || argument.block_pass_type?
          end)
          required = parameters.count { |parameter| parameter.type?(:arg, :mlhs) }
          supplied_optional = [positionals.size - required, 0].max
          keyword_names = if keywords
            literal_entries(keywords).filter_map { |entry| entry&.first }
          else
            []
          end

          parameters.select(&:optarg_type?).drop(supplied_optional) +
            parameters.select { |parameter| parameter.kwoptarg_type? && !keyword_names.include?(parameter.name) }
        end

        def expand_positionals(arguments)
          arguments.flat_map do |argument|
            if !argument.splat_type?
              [argument]
            elsif argument.children.first&.array_type?
              expand_positionals(argument.children.first.values)
            else
              []
            end
          end
        end

        def definitions_in(scope)
          @definitions_by_scope[scope] ||= scope.each_descendant.each_with_object({}) do |node, definitions|
            name = defined_method_name(node)
            next unless name
            next unless enclosing_scope(node).equal?(scope) && node.each_ancestor(:def, :defs).none? &&
              !deferred_body?(node) && !statically_unreachable?(node)

            definitions[name] = node
          end
        end

        def defined_method_name(node)
          return node.method_name if node.def_type?
          return unless node.any_block_type?

          send = node.send_node
          return unless send.method?(:define_method)
          return unless send.receiver.nil? || send.receiver.self_type?

          name = send.first_argument
          name.value.to_sym if name&.type?(:sym, :str)
        end

        def report_if_external(send, hook)
          return if IGNORED_METHODS.include?(send.method_name)

          const = send.receiver
          return if const.short_name.to_s.end_with?(*ignored_suffixes)

          path = const.const_name
          return unless external_constant?(path)

          add_offense(const, message: format(MSG, const: path, hook: hook))
        end

        def external_constant?(path)
          external_constants.any? do |prefix|
            path == prefix || path.start_with?("#{prefix}::")
          end
        end

        def external_constants
          @external_constants ||= (
            Array(cop_config["ExternalConstants"]) + Array(cop_config["AdditionalExternalConstants"])
          ).map { |name| name.to_s.delete_prefix("::") }.reject(&:empty?)
        end

        def ignored_suffixes
          @ignored_suffixes ||= Array(cop_config["IgnoredSuffixes"]).map(&:to_s).reject(&:empty?)
        end
      end
    end
  end
end
