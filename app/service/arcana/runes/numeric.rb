class Arcana::Runes::Numeric < Arcana::Runes::Base
  def transmute(value)
    case value
    when FalseClass, NilClass then 0
    when TrueClass then 1
    when ::Array, ::Hash then value.length
    else value.to_f.then { |n| n.to_i == n ? n.to_i : n }
    end
  rescue NoMethodError
    value.respond_to?(:id) ? transmute(value.id) : 0
  end

  def self.op(val1, operator, val2)
    raise ::Arcana::CastError, "invalid operator" unless operator.in?([
      "+",
      "-",
      "*",
      "/",
      "%",
      "^log",
])

    return transmute(val1) / transmute(val2).to_f if operator == "/"
    return Math.log(transmute(val1)) / Math.log(transmute(val2)) if operator == "^log"

    transmute(val1).send(operator, transmute(val2))
  end

  def op(val1, operator, val2)
    raise ::Arcana::CastError, "invalid operator" unless operator.in?([
      "+",
      "-",
      "*",
      "/",
      "%",
      "^log",
])

    return transmute(val1) / transmute(val2).to_f if operator == "/"
    return Math.log(transmute(val1)) / Math.log(transmute(val2)) if operator == "^log"

    transmute(val1).send(operator, transmute(val2))
  end

  def op!(val1, operator, val2)
    raise ::Arcana::CastError, "invalid operator" unless operator.in?([
      "+=",
      "-=",
      "*=",
      "/=",
      "%=",
])

    operator = operator[0] # Remove the `=`

    return transmute(val1) / transmute(val2).to_f if operator == "/"
    return Math.log(transmute(val1)) / Math.log(transmute(val2)) if operator == "^log"

    transmute(val1).send(operator, transmute(val2))
  end

  def evaluate(text)
    Dentaku(text)
  end

  def random(min, max, decimals)
    random_number = min + (rand * (max - min))
    random_number.round(decimals)
  end
end

# [Numeric]::number
# [ ]  #new(Any::Numeric)
# [ ]  #pi(TAB "π" TAB)
# [ ]  #e(TAB "e" TAB)
# [ ]  #inf()
# [ ]  #rand(Numeric:min Numeric:max Numeric?:figures)
# [ ]  .round(Numeric(0))
# [ ]  .floor
# [ ]  .ceil
# [ ]  .op(["+" "-" "*" "/" "^log"] Numeric)
# [ ]  .abs
# [ ]  .sqrt
# [ ]  .squared
# [ ]  .cubed
# [ ]  .log(Numeric)
# [ ]  .root(Numeric)
# [ ]  .exp(Numeric)
# [ ]  .zero?::Boolean
# [ ]  .even?::Boolean
# [ ]  .odd?::Boolean
# [ ]  .prime?::Boolean
# [ ]  .whole?::Boolean
# [ ]  .positive?::Boolean
# [ ]  .negative?::Boolean
