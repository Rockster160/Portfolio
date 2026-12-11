module Dispel
  # A dispel never reaches past the interaction it walks back. A row it would
  # delete that something else has since hung rows off (completions on a new
  # chore, a game played against a logged event) would take those with it, or
  # leave them pointing at nothing, so the whole walk is refused up front and
  # the reply names what has to go first.
  #
  # Rows the same interaction made are its own and go with it: the walk takes
  # each of them away before the row they hang off.
  module Dependents
    module_function

    # The refusal, or nil when nothing blocks.
    def blocking(interaction)
      ours = own_rows(interaction)
      reasons = interaction.effects.order(id: :desc).filter_map { |effect|
        record = Records.removing(effect)
        next if record.nil?

        counts = hanging(record).filter_map { |klass, ids|
          count = (ids.map(&:to_s) - ours.fetch(klass.table_name, [])).size
          [klass, count] if count.positive?
        }
        next if counts.empty?

        [effect.title, counts]
      }
      sentence(reasons) if reasons.any?
    end

    # Every row pointing at the record that isn't its own, by the class it
    # belongs to: through the model's associations, and through any foreign
    # key a table holds on it without one. Rows it owns (Dispellable `owns`) go
    # with it, so what hangs off THEM is looked at instead.
    def hanging(record, found={})
      owns = record.class.try(:dispel_options).to_h.fetch(:owns, {})
      seen = Set.new
      record.class.reflect_on_all_associations.each { |reflection|
        next unless %i[has_many has_one].include?(reflection.macro)
        next if reflection.through_reflection?

        klass = reflection.klass
        next unless seen.add?([klass.table_name, reflection.foreign_key.to_s])

        scope = klass.unscoped.where(reflection.foreign_key => record.id)
        scope = scope.where(reflection.type => record.class.polymorphic_name) if reflection.type
        if owns.key?(reflection.name)
          owned = owns[reflection.name]&.call(scope) || scope
          owned.find_each { |row| hanging(row, found) }
          scope = scope.where.not(klass.primary_key => owned.select(klass.primary_key))
        end
        add(found, klass, scope.pluck(klass.primary_key))
      }
      foreign_keys_to(record.class.table_name).each { |table, column|
        next unless seen.add?([table, column])

        klass = model_for(table)
        next if klass.nil?

        add(found, klass, klass.unscoped.where(column => record.id).pluck(klass.primary_key))
      }
      found
    end

    def add(found, klass, ids)
      (found[klass] ||= []).concat(ids) if ids.any?
    end

    # Rows the interaction created, by table, ids as strings.
    def own_rows(interaction)
      interaction.effects.select(&:op_created?).each_with_object({}) { |effect, rows|
        table = effect.target_type.safe_constantize.try(:table_name)
        (rows[table] ||= []) << effect.target_id.to_s if table
      }
    end

    # Read once per process: the schema only changes with a deploy, which
    # restarts it.
    def foreign_keys_to(table)
      @foreign_keys ||= (
        connection = ActiveRecord::Base.connection
        connection.tables.each_with_object(Hash.new { |hash, key| hash[key] = [] }) { |from, keys|
          connection.foreign_keys(from).each { |fk| keys[fk.to_table] << [from, fk.column] }
        }
      )
      @foreign_keys[table]
    end

    def model_for(table)
      klass = table.classify.safe_constantize
      return klass if klass.is_a?(Class) && klass < ActiveRecord::Base && klass.table_name == table

      ActiveRecord::Base.descendants.find { |model|
        !model.abstract_class? && model.table_name == table
      }
    end

    def sentence(reasons)
      total = reasons.sum { |_title, counts| counts.sum(&:last) }
      parts = reasons.map { |title, counts|
        rows = counts.map { |klass, count| amount(klass, count) }
        "the #{title} has #{rows.to_sentence} added since"
      }
      "#{parts.join("; ")}. Dispel or delete #{total == 1 ? "it" : "them"} first"
    end

    def amount(klass, count)
      name = klass.model_name.human.downcase
      return "#{count} #{name.pluralize}" if count > 1

      "#{name.match?(/\A[aeiou]/) ? "an" : "a"} #{name}"
    end
  end
end
