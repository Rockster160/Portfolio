class MeConstraint
  def matches?(request)
    !!RequestUser.for(request)&.me?
  end
end
