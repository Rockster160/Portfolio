class Arcana::Runes::Sigil < Arcana::Runes::Base
  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  def execute(line)
    case line.methodname
    when :cast then run(line)
    end
  end

  private

  def run(line)
    @ctx[:args] = {}
    arg_list, content = token_val(line.objname).values
    arg_list.split(/[,\s]+/).each_with_index { |arg_name, idx|
      break if idx >= line.arg.length

      @ctx[:args][arg_name.to_sym] = evalarg(line.arg[idx])
    }
    lines = ::Arcana::Parser.from_code(content)
    @casting.execute_block(lines, @ctx).tap {
      @ctx.delete(:args)
      @ctx[:break] = false
      @ctx[:next] = false
    }
  end
end
