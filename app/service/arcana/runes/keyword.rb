class Arcana::Runes::Keyword < Arcana::Runes::Base
  # def transmute(value)
  #   case value
  #   when ::Hash then ::JSON.stringify(value)
  #   when ::Array then ::JSON.stringify(value)
  #   # when ::String then value
  #   else value.to_s
  #   end
  # end

  def execute(line)
    case line.methodname
    when :Next
      @ctx[:next] = true
      evalarg(line.arg)
    when :Break, :SigilReturn
      @ctx[:break] = true
      evalarg(line.arg)
    when :When then nil # No-op, handled by Universal#logic_case
    when :Else then nil # No-op, handled by Universal#logic_case
    when :Arg then @ctx.dig(:args, evalarg(line.arg).to_s.to_sym)
    when :Item then nil # No-op, this is handled within the Array#splat method
    when :NamedArg then nil # No-op, handled by Universal#splatParams
    when :Key then @ctx[:key]
    when :Index then @ctx[:index]
    when :Value, :Object then @ctx[:value]
    # The instance a class method was called on (Arcana::Runes::ArchetypeInstance).
    when :Self
      input = @casting.input_data
      input.is_a?(::Hash) ? ::Instance.find_by(id: input[:self], user_id: @casting.user.id) : nil
    else
      evalarg(line.arg) if line.args.present?
    end
  end
end
