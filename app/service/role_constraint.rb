class RoleConstraint
  def initialize(*roles)
    @roles = roles.map(&:to_sym)
  end

  def matches?(request)
    user = RequestUser.for(request)
    return false if user.blank?

    @roles.include? user.role.to_sym
  end
end
