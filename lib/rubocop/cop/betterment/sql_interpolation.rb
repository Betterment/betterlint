# frozen_string_literal: true

module RuboCop
  module Cop
    module Betterment
      # Detects SQL built with string interpolation, and raw SQL passed through a variable.
      #
      # The cop cannot know whether a receiver is an ActiveRecord relation, so it matches on method
      # names. For query methods (`where`, `order`, `joins`, ...) it only flags interpolated string
      # literals, because a variable passed to those is usually a conditions hash. For methods that
      # only accept SQL (`find_by_sql`, `Arel.sql`, and `execute`, `exec_query`, `select_all`, ...
      # called on a `connection`) it also flags any argument that is not a literal or constant.
      #
      # Interpolated values are allowed when their shape shows they are safe: literals, constants,
      # a conditional whose branches are all safe, nested string literals, and calls to the methods
      # listed in `AllowedMethods` (quoting helpers, `table_name`, `to_sql`, ...).
      #
      # A local variable is judged by the value it was assigned, when `Utils::Parser.local_assignment`
      # can tell what that is. So SQL built in a heredoc and then passed in a variable is checked like
      # the heredoc itself, and a value quoted into a variable first is still allowed.
      class SQLInterpolation < Base
        INTERPOLATION_MSG = <<~TEXT
          Avoid interpolating values into SQL. Pass them as bind parameters (`?` or `:name`), hash conditions, or Arel instead.
          If the value is already safe, quote it inline (for example `connection.quote`) or use a constant.

          See here for more information on this cop:
          https://github.com/Betterment/betterlint/blob/main/README.md#bettermentsqlinterpolation
        TEXT

        NON_LITERAL_MSG = <<~TEXT
          Pass SQL to `%<method>s` as a string literal or constant, so it can be checked for interpolation. Pass values as bind parameters.

          See here for more information on this cop:
          https://github.com/Betterment/betterlint/blob/main/README.md#bettermentsqlinterpolation
        TEXT

        # Methods whose first argument may be a SQL fragment. Only interpolated literals are flagged.
        # `where.not` is matched separately, since `not` is only a query method after `where`.
        QUERY_METHODS = %i(
          delete_all from find_by group having joins left_joins left_outer_joins lock order reorder
          rewhere sanitize_sql sanitize_sql_array sanitize_sql_for_conditions select update_all where
        ).to_set.freeze

        # Methods whose first argument is always SQL, whatever the receiver.
        RAW_SQL_METHODS = %i(count_by_sql find_by_sql).freeze

        # Methods whose first argument is always SQL when called on a database connection.
        CONNECTION_METHODS = %i(
          exec_delete exec_insert exec_query exec_update execute select_all select_one select_rows select_value
          select_values
        ).to_set.freeze

        # Zero-argument String methods that don't change whether a string is a literal.
        STRING_WRAPPERS = %i(chomp dup freeze squish strip).freeze

        SAFE_LITERAL_TYPES = %i(str sym int float rational complex nil true false const).freeze

        RESTRICT_ON_SEND = [*QUERY_METHODS, *RAW_SQL_METHODS, *CONNECTION_METHODS, :not, :sql].freeze

        # @!method arel_sql?(node)
        def_node_matcher :arel_sql?, '(send (const {nil? cbase} :Arel) :sql _)'

        # @!method connection_query?(node)
        def_node_matcher :connection_query?, <<~PATTERN
          (call
            {(send _ {:connection :lease_connection}) (lvar {:connection :conn})}
            %CONNECTION_METHODS
            ...)
        PATTERN

        # @!method query_call?(node)
        def_node_matcher :query_call?, <<~PATTERN
          {(call _ %QUERY_METHODS ...) (call (send _ :where) :not ...)}
        PATTERN

        def on_send(node)
          sql = node.first_argument
          return if sql.nil?

          if raw_sql_call?(node)
            check_raw_sql(node, sql)
          elsif query_call?(node)
            check_interpolation(sql)
          end
        end
        alias on_csend on_send

        private

        def raw_sql_call?(node)
          arel_sql?(node) || connection_query?(node) || RAW_SQL_METHODS.include?(node.method_name)
        end

        def check_raw_sql(node, argument)
          sql = sql_string(argument)
          return if sql.nil? || sql.str_type? || sql.const_type? || allowed_call?(sql)

          if sql.dstr_type?
            check_interpolation(sql)
          else
            # Report the argument itself, not the value a local variable was assigned.
            add_offense(sql_string(argument, follow_locals: false), message: format(NON_LITERAL_MSG, method: node.method_name))
          end
        end

        def check_interpolation(sql)
          sql = sql_string(sql)
          return unless sql&.dstr_type?

          unsafe_interpolations(sql).each do |interpolation|
            add_offense(interpolation, message: INTERPOLATION_MSG)
          end
        end

        # Strips `.squish` and friends, takes the SQL out of the `[sql, *binds]` array form, and follows
        # local variables to the value they were assigned.
        def sql_string(node, follow_locals: true)
          node = follow_locals ? resolve(node) : unwrap_string(node)
          node = node.children.first if node&.array_type?
          follow_locals ? resolve(node) : unwrap_string(node)
        end

        def resolve(node)
          node = unwrap_string(node)
          while node&.lvar_type? && (value = Utils::Parser.local_assignment(node))
            node = unwrap_string(value)
          end
          node
        end

        def unwrap_string(node)
          node = node.receiver while string_wrapper?(node)
          node
        end

        def string_wrapper?(node)
          node&.send_type? && STRING_WRAPPERS.include?(node.method_name) && !node.arguments? && !node.receiver.nil?
        end

        def unsafe_interpolations(dstr)
          dstr.each_child_node.flat_map do |child|
            if child.begin_type?
              safe_value?(child) ? [] : [child]
            elsif child.dstr_type?
              unsafe_interpolations(child)
            else
              []
            end
          end
        end

        def safe_value?(node)
          return true if node.nil?

          node = resolve(node)
          return true if SAFE_LITERAL_TYPES.include?(node.type)

          case node.type
          when :begin then node.children.all? { |child| safe_value?(child) }
          when :dstr then unsafe_interpolations(node).empty?
          when :if then safe_value?(node.if_branch) && safe_value?(node.else_branch)
          when :send, :csend then allowed_call?(node)
          else false
          end
        end

        def allowed_call?(node)
          node.call_type? && allowed_methods.include?(node.method_name)
        end

        def allowed_methods
          @allowed_methods ||= Array(cop_config['AllowedMethods']).to_set(&:to_sym)
        end
      end
    end
  end
end
