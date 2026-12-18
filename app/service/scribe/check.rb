module Scribe
  # Everything a drafted spell has to pass before anyone is asked to approve it.
  #
  # Arcana::Validator on the code, plus the three things it never looks at: code
  # that parses to nothing at all (which it reads as valid), the attunement, and
  # the prophecy. A problem comes back as a sentence the drafting model can act on.
  module Check
    module_function

    # `{errors: [...], warnings: [...]}` for a spell with these columns.
    # `schema:` is a branch's schema.txt to check the code against, for a spell
    # that uses what the branch adds; the deployed one when it's nil.
    def call(user, code:, attunement: nil, prophecy: nil, schema: nil)
      errors   = []
      warnings = []
      code     = code.to_s

      if code.strip.empty?
        errors << "There's no code."
      else
        found = Arcana::Validator.validate(
          code,
          schema:           schema,
          user_class_names: ::Archetype.where(user: user).pluck(:name),
        )
        errors.concat(found.errors.map { |error| line(error) })
        warnings.concat(found.warnings.map { |error| line(error) })
        errors << "None of the code could be read as Arcana statements." if parsed_nothing?(code)
      end

      if attunement.present?
        fault = Arcana::AttunementMatch.fault(attunement.to_s)
        errors << "Attunement: #{fault}" if fault
      end

      if prophecy.present?
        complaint = CronParse.complaint(prophecy.to_s, user)
        errors << "Prophecy: #{complaint}" if complaint
        warnings.concat(CronParse.warnings(prophecy.to_s, user).map { |note| "Prophecy: #{note}" })
      end

      { errors: errors.uniq, warnings: warnings.uniq }
    end

    def line(error)
      [("[#{error.varname}]" if error.varname.present?), error.message].compact.join(" ")
    end

    # Text with no statement shape anywhere in it parses to zero lines, and the
    # validator has nothing to complain about.
    def parsed_nothing?(code)
      statements = code.lines.map(&:strip).reject { |text| text.empty? || text.start_with?("#") }
      statements.any? && Arcana::Parser.from_code(code).empty?
    end
  end
end
