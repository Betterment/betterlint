# frozen_string_literal: true

module RuboCop
  module Cop
    module Betterment
      module Utils
        module Parser
          # Nodes that start a new local variable scope.
          LOCAL_SCOPE_TYPES = %i(def defs class module sclass).freeze

          # Blocks can see the locals around them, but locals first assigned inside a block stay in the block.
          BLOCK_TYPES = %i(block numblock itblock).freeze

          ARGUMENT_TYPES = %i(arg optarg restarg kwarg kwoptarg kwrestarg blockarg shadowarg).freeze

          # Methods that change their receiver in place, so a variable's assigned value no longer describes it.
          MUTATING_METHODS = %i(<< []= append clear concat delete insert prepend push replace store unshift update).freeze

          def self.get_root_token(node) # rubocop:disable Metrics/PerceivedComplexity
            return nil unless node

            return get_root_token(node.receiver) if node.receiver

            # rubocop:disable InternalAffairs/NodeDestructuring
            if node.send_type?
              name = node.method_name
            elsif node.variable?
              name, = *node
            elsif node.literal?
              _, name = *node
            elsif node.const_type?
              name = node.const_name.to_sym
            elsif node.sym_type?
              name = node.value
            elsif node.self_type?
              name = :self
            elsif node.block_pass_type?
              name, = *node.children
            else
              name = nil
            end
            # rubocop:enable InternalAffairs/NodeDestructuring

            name
          end

          def self.get_return_values(node)
            return [] unless node
            return explicit_returns(node) + get_return_values(node.body) if node.def_type?
            return [node] if node.literal? || node.variable?

            case node.type
            when :begin
              get_return_values(node.children.last)
            when :block
              get_return_values(node.body)
            when :if
              if_rets = get_return_values(node.if_branch)
              else_rets = get_return_values(node.else_branch)
              if_rets + else_rets
            when :case
              cases = []
              node.each_when do |block|
                cases += get_return_values(block.body)
              end

              cases + get_return_values(node.else_branch)
            when :send
              [node]
            else
              []
            end
          end

          def self.explicit_returns(node)
            node.descendants.select(&:return_type?).filter_map do |x|
              x&.children&.first
            end
          end

          def self.params_from_arguments(arguments)
            parameter_names = []

            arguments.each do |arg|
              if arg.hash_type?
                arg.children.each do |pair|
                  value = pair.value
                  parameter_names << value.value if value.type?(:sym, :str)
                end
              elsif arg.type?(:sym, :str)
                parameter_names << arg.value
              end
            end

            parameter_names
          end

          def self.get_extracted_parameters(node, param_aliases: []) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
            return [] unless node.send_type?

            parameter_names = []
            aliases = param_aliases | %i(params)

            if node.method?(:[]) && aliases.include?(get_root_token(node))
              return node.arguments.select { |x|
                x.type?(:sym, :str)
              }.map(&:value)
            end

            children = node.descendants.select do |child|
              child.send_type? && aliases.include?(child.method_name)
            end

            children.each do |child|
              ancestors = child.ancestors.select do |ancestor|
                ancestor.send_type? && ancestor.method?(:permit)
              end

              ancestors.each do |ancestor|
                parameter_names += params_from_arguments(ancestor.arguments)
              end
            end

            parameter_names.map(&:to_sym)
          end

          def self.get_instance_methods(node) # rubocop:disable Metrics/PerceivedComplexity
            raise ArgumentError, 'must be a class node' unless node&.class_type?

            methods = node.descendants.select(&:def_type?).to_h do |method|
              [method.method_name, get_return_values(method)]
            end

            node.descendants.each do |descendant|
              lhs, rhs = *descendant
              if descendant.equals_asgn? && !descendant.type.equal?(:casgn) && rhs&.send_type?
                methods[lhs] = [rhs]
              end
            end

            methods
          end

          # Returns the value a local variable holds where it's read, or nil when that can't be known.
          #
          # The value is known when the variable is assigned exactly once in its scope (the enclosing
          # method, class body, or file), with a plain `name = value`, before the read, and not inside a block
          # the read is outside of. Anything else returns nil: method and block arguments, reassignment,
          # `||=` and `+=`, multiple assignment, regexp named captures, and calls like `<<` or bang methods
          # that change the value in place.
          #
          # An assignment inside a conditional still counts, so the variable may also be nil.
          def self.local_assignment(lvar_node) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
            return nil unless lvar_node&.lvar_type?

            name = lvar_node.children.first
            scope = lvar_node.each_ancestor(*LOCAL_SCOPE_TYPES).first || lvar_node.each_ancestor.to_a.last
            return nil if scope.nil?

            bindings = []
            each_scope_node(scope) do |node|
              bindings << node if binds_local?(node, name)
              return nil if mutates_local?(node, name)
            end
            return nil unless bindings.one?

            assignment = bindings.first
            value = assignment.children[1] if assignment.lvasgn_type?
            return nil if value.nil?
            return nil unless assignment.source_range.end_pos <= lvar_node.source_range.begin_pos
            return nil unless visible_from?(assignment, lvar_node, scope)

            value
          end

          # Yields every node in `scope` that shares its local variables, skipping nested methods and classes.
          def self.each_scope_node(scope, &block)
            scope.each_child_node do |child|
              next if child.type?(*LOCAL_SCOPE_TYPES)

              yield child
              each_scope_node(child, &block)
            end
          end

          def self.binds_local?(node, name)
            return true if node.match_with_lvasgn_type?

            node.type?(:lvasgn, *ARGUMENT_TYPES) && node.children.first == name
          end

          def self.mutates_local?(node, name)
            return false unless node.call_type? && node.receiver&.lvar_type? && node.receiver.children.first == name

            node.bang_method? || MUTATING_METHODS.include?(node.method_name)
          end

          # A local first assigned inside a block can only be read inside that block.
          def self.visible_from?(assignment, read, scope)
            read_ancestors = read.each_ancestor.to_a
            assignment.each_ancestor.take_while { |node| !node.equal?(scope) }.all? do |node|
              !node.type?(*BLOCK_TYPES) || read_ancestors.any? { |ancestor| ancestor.equal?(node) }
            end
          end

          private_class_method :each_scope_node, :binds_local?, :mutates_local?, :visible_from?
        end
      end
    end
  end
end
