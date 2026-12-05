module JilDrafts
  # Everything a drafted task has to pass before anyone is asked to approve it.
  #
  # Jil::Validator on the code, plus the three things it never looks at: code
  # that parses to nothing at all (which it reads as valid), the listener, and
  # the cron. A problem comes back as a sentence the drafting model can act on.
  module Check
    module_function

    # `{errors: [...], warnings: [...]}` for a task with these columns.
    # `schema:` is a branch's schema.txt to check the code against, for a task
    # that uses what the branch adds; the deployed one when it's nil.
    def call(user, code:, listener: nil, cron: nil, schema: nil)
      errors   = []
      warnings = []
      code     = code.to_s

      if code.strip.empty?
        errors << "There's no code."
      else
        found = Jil::Validator.validate(code, schema: schema)
        errors.concat(found.errors.map { |error| line(error) })
        warnings.concat(found.warnings.map { |error| line(error) })
        errors << "None of the code could be read as Jil statements." if parsed_nothing?(code)
      end

      if listener.present?
        fault = Jil::ListenerMatch.fault(listener.to_s)
        errors << "Listener: #{fault}" if fault
      end

      if cron.present?
        complaint = CronParse.complaint(cron.to_s, user)
        errors << "Cron: #{complaint}" if complaint
        warnings.concat(CronParse.warnings(cron.to_s, user).map { |note| "Cron: #{note}" })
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
      statements.any? && Jil::Parser.from_code(code).empty?
    end
  end
end
