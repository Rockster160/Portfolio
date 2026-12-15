class CreateCompanies < ActiveRecord::Migration[8.0]
  def up
    create_table :companies do |t|
      t.belongs_to :user, null: false, foreign_key: true
      t.text :name, null: false
      t.text :code, null: false

      t.timestamps
    end
    add_index(
      :companies,
      "user_id, lower(name)",
      unique: true,
      name:   :index_companies_on_user_and_name,
    )
    add_index :companies, [:user_id, :code], unique: true

    add_reference :invoices, :company, foreign_key: true

    backfill_companies
    change_column_null :invoices, :company_id, false
  end

  def down
    remove_reference :invoices, :company
    drop_table :companies
  end

  private

  # Each existing invoice's first Bill to line becomes its company, keeping the
  # client code its number already carries so no number changes.
  def backfill_companies
    rows = select_rows(
      "SELECT id, user_id, recipient, number, created_at FROM invoices ORDER BY created_at, id",
    )
    rows.each do |id, user_id, recipient, number, created_at|
      name = recipient.to_s.lines.first.to_s.strip.presence || number
      company_id = select_value(
        <<~SQL,
          SELECT id FROM companies
          WHERE user_id = #{quote(user_id)} AND lower(name) = lower(#{quote(name)})
        SQL
      )
      company_id ||= insert_company(user_id, name, number, created_at)
      execute("UPDATE invoices SET company_id = #{quote(company_id)} WHERE id = #{quote(id)}")
    end
  end

  def insert_company(user_id, name, number, created_at)
    base = number.to_s[/\A\d{4}-([A-Z0-9]+)-\d+\z/, 1]
    base ||= name.scan(/[[:alnum:]]+/).map(&:first).join.upcase
    taken = select_values("SELECT code FROM companies WHERE user_id = #{quote(user_id)}")
    code = base
    suffix = 1
    code = "#{base}#{suffix += 1}" while taken.include?(code)

    select_value(
      <<~SQL,
        INSERT INTO companies (user_id, name, code, created_at, updated_at)
        VALUES (
          #{quote(user_id)}, #{quote(name)}, #{quote(code)},
          #{quote(created_at)}, #{quote(created_at)}
        )
        RETURNING id
      SQL
    )
  end
end
