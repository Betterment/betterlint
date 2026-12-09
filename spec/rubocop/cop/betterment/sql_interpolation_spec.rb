# frozen_string_literal: true

require 'spec_helper'

describe RuboCop::Cop::Betterment::SQLInterpolation, :betterlint_config do
  context 'when a query method receives an interpolated string' do
    it 'reports an offense for a local variable interpolated into a where clause' do
      expect_offense(<<~'RUBY')
        posts.where("title ilike '#{prefix}%'")
                                  ^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for each dynamic value in the string' do
      expect_offense(<<~'RUBY')
        users.find_by("#{field} = '#{value}'")
                       ^^^^^^^^ Avoid interpolating values into SQL.[...]
                                   ^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense inside a squished heredoc' do
      expect_offense(<<~'RUBY')
        joins(<<~SQL.squish)
          JOIN comments ON comments.post_id = #{post_id}
                                              ^^^^^^^^^^ Avoid interpolating values into SQL.[...]
        SQL
      RUBY
    end

    it 'reports an offense for where.not' do
      expect_offense(<<~'RUBY')
        User.where.not("id = #{params[:id]}")
                             ^^^^^^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for the array form of conditions' do
      expect_offense(<<~'RUBY')
        User.where(["name = '#{name}' AND id = ?", id])
                             ^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense through safe navigation' do
      expect_offense(<<~'RUBY')
        relation&.order("#{column} DESC")
                         ^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for a conditional with a dynamic branch' do
      expect_offense(<<~'RUBY')
        order("name #{descending ? direction : 'ASC'}")
                    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for a dynamic value in a nested string' do
      expect_offense(<<~'RUBY')
        where("name LIKE #{"'%#{term}%'"}")
                         ^^^^^^^^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for a local variable holding a dynamic value' do
      expect_offense(<<~'RUBY')
        column = params[:sort]
        order("#{column} DESC")
               ^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for interpolation in SQL built in a local variable first' do
      expect_offense(<<~'RUBY')
        def search(term)
          condition = "name ilike '%#{term}%'"
                                    ^^^^^^^ Avoid interpolating values into SQL.[...]
          where(condition)
        end
      RUBY
    end

    it 'reports an offense once for Arel.sql passed to order' do
      expect_offense(<<~'RUBY')
        order(Arel.sql("#{column} DESC"))
                        ^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end
  end

  context 'when a raw SQL method receives SQL' do
    it 'reports an offense for interpolation in a connection query' do
      expect_offense(<<~'RUBY')
        connection.select_value("SELECT COUNT(*) FROM #{table}")
                                                      ^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end

    it 'reports an offense for a connection yielded by with_connection' do
      expect_offense(<<~'RUBY')
        connection_pool.with_connection do |connection|
          connection.select_value("SELECT COUNT(*) FROM #{table}")
                                                        ^^^^^^^^ Avoid interpolating values into SQL.[...]
        end
      RUBY
    end

    it 'reports an offense for SQL passed to a connection through a variable' do
      expect_offense(<<~RUBY)
        ActiveRecord::Base.connection.exec_query(sql)
                                                 ^^^ Pass SQL to `exec_query` as a string literal or constant[...]
      RUBY
    end

    it 'reports an offense for SQL passed to Arel.sql through a variable' do
      expect_offense(<<~RUBY)
        order(Arel.sql(sort_sql))
                       ^^^^^^^^ Pass SQL to `sql` as a string literal or constant[...]
      RUBY
    end

    it 'reports an offense for SQL passed to find_by_sql through a variable' do
      expect_offense(<<~RUBY)
        User.find_by_sql([query, id])
                          ^^^^^ Pass SQL to `find_by_sql` as a string literal or constant[...]
      RUBY
    end

    it 'reports an offense for interpolation in SQL held in a local variable' do
      expect_offense(<<~'RUBY')
        def count(table)
          sql = <<~SQL
            SELECT COUNT(*) FROM #{table}
                                 ^^^^^^^^ Avoid interpolating values into SQL.[...]
          SQL
          connection.select_value(sql)
        end
      RUBY
    end

    it 'reports an offense at the argument for a local variable that cannot be followed' do
      expect_offense(<<~RUBY)
        def run
          sql = build_sql
          connection.execute(sql)
                             ^^^ Pass SQL to `execute` as a string literal or constant[...]
        end
      RUBY
    end

    it 'reports an offense for a local variable that is reassigned or changed in place' do
      expect_offense(<<~RUBY)
        def run(where_clause)
          sql = 'SELECT * FROM users'
          sql += where_clause
          connection.execute(sql)
                             ^^^ Pass SQL to `execute` as a string literal or constant[...]
        end
      RUBY

      expect_offense(<<~RUBY)
        def run(id)
          sql = 'SELECT * FROM users WHERE id = '
          sql << id
          connection.execute(sql)
                             ^^^ Pass SQL to `execute` as a string literal or constant[...]
        end
      RUBY
    end

    it 'reports an offense for SQL passed in as a method argument' do
      expect_offense(<<~RUBY)
        def run(sql)
          connection.execute(sql)
                             ^^^ Pass SQL to `execute` as a string literal or constant[...]
        end
      RUBY
    end

    it 'reports an offense for SQL built by concatenation' do
      expect_offense(<<~RUBY)
        connection.execute("DELETE FROM users WHERE id = " + id)
                           ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Pass SQL to `execute` as a string literal or constant[...]
      RUBY
    end
  end

  context 'when the SQL is safe' do
    it 'does not report an offense for bind parameters' do
      expect_no_offenses(<<~'RUBY')
        posts.where('title ilike ?', "#{prefix}%")
        posts.where('title ilike :title', title: "#{prefix}%")
      RUBY
    end

    it 'does not report an offense for hash conditions or variables passed to query methods' do
      expect_no_offenses(<<~RUBY)
        User.where(name: name)
        User.where(conditions)
        User.order(sort_attributes)
      RUBY
    end

    it 'does not report an offense for constants, literals and allowed methods' do
      expect_no_offenses(<<~'RUBY')
        where("NOT #{ARCHIVED_SQL}")
        reorder(Arel.sql("#{Post::RANK_SQL}, #{TIEBREAK_SQL}"))
        from("#{table_name} parents")
        where("id = #{connection.quote(id)}")
        where("author_id IN (#{admins.select(:id).to_sql})")
        where("position < #{limit.to_i}")
        where("status = #{'published'} AND version = #{3}")
      RUBY
    end

    it 'does not report an offense for a conditional whose branches are literals' do
      expect_no_offenses(<<~'RUBY')
        order("created_at #{direction == :desc ? 'DESC NULLS LAST' : 'ASC NULLS FIRST'}")
      RUBY
    end

    it 'does not report an offense for a nested heredoc subquery without dynamic values' do
      expect_no_offenses(<<~'RUBY')
        order(Arel.sql("(#{<<~SUBQUERY.squish}) DESC"))
          SELECT MAX(comments.created_at) FROM comments WHERE comments.post_id = posts.id
        SUBQUERY
      RUBY
    end

    it 'does not report an offense for literal or constant SQL passed to raw SQL methods' do
      expect_no_offenses(<<~RUBY)
        connection.execute(<<~SQL.squish)
          SELECT DISTINCT author_id FROM posts
        SQL
        ActiveRecord::Base.connection.exec_query(REPORT_SQL, 'Report', binds)
        Arel.sql('COALESCE(published_at, created_at) DESC')
        User.find_by_sql(['SELECT * FROM users WHERE id = ?', id])
      RUBY
    end

    it 'does not report an offense for sanitized or generated SQL passed to raw SQL methods' do
      expect_no_offenses(<<~RUBY)
        connection.execute(sanitize_sql_array(['SELECT * FROM users WHERE id = ?', id]))
        connection.select_all(query.to_sql)
      RUBY
    end

    it 'does not report an offense for literal SQL held in a local variable' do
      expect_no_offenses(<<~RUBY)
        def households(advisor, start_date, end_date)
          sql = <<~SQL
            SELECT household_id FROM households_for_advisor_range($1::bigint, $2::date, $3::date)
          SQL
          ActiveRecord::Base.connection.exec_query(sql, 'Households', [advisor.id, start_date, end_date])
        end

        def upsert(service)
          query = <<-SQL.squish
            INSERT INTO rate_limited_requests (service) VALUES (?)
          SQL
          bind_params = [service]
          find_by_sql([query, *bind_params])
        end

        def sorted
          activity_order = <<~SQL.squish
            COALESCE(completed_at, created_at) DESC
          SQL
          order(Arel.sql(activity_order))
        end
      RUBY
    end

    it 'does not report an offense for safe values held in local variables' do
      expect_no_offenses(<<~'RUBY')
        def with_lock
          connection_pool.with_connection do |connection|
            quoted_lock_id = connection.quote(LOCK_ID)
            connection.select_value("SELECT pg_try_advisory_lock(#{quoted_lock_id})")
          end
        end

        def recreate(name)
          database = PG::Connection.quote_ident(name)
          connection.exec_query("DROP DATABASE IF EXISTS #{database}")
        end

        def latest
          accounts = Account.table_name
          where("latest.account_id = #{accounts}.id")
        end

        def open_ids
          managed_sql = ManagedAccount.open.select(:id).to_sql
          cte = <<~SQL
            WITH open_accounts AS (#{managed_sql}) SELECT id FROM open_accounts
          SQL
          joins("JOIN (#{cte}) open_ids USING (id)")
        end
      RUBY
    end

    it 'does not report an offense for execute on something other than a connection' do
      expect_no_offenses(<<~'RUBY')
        MySchema.execute(query_string, variables: {})
        command.execute("#{name}")
      RUBY
    end

    it 'does not report an offense for not outside of where.not' do
      expect_no_offenses(<<~'RUBY')
        matcher.not("#{value}")
      RUBY
    end
  end

  context 'when sanitize_sql_array receives an interpolated string' do
    it 'reports an offense' do
      expect_offense(<<~'RUBY')
        sanitize_sql_array(["SELECT * FROM #{table} WHERE id = ?", id])
                                           ^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end
  end

  context 'with custom AllowedMethods' do
    let(:cop_config) { { 'AllowedMethods' => %w(safe_column) } }

    it 'reports an offense for methods missing from the configured list' do
      expect_offense(<<~'RUBY')
        order("#{safe_column} DESC")
        where("id = #{connection.quote(id)}")
                    ^^^^^^^^^^^^^^^^^^^^^^^ Avoid interpolating values into SQL.[...]
      RUBY
    end
  end
end
