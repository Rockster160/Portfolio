# Who someone means by a name, among the people they could ask to an event:
# those they share a calendar with or keep as a contact, by any name they'd be
# shown under, then anyone at all by an exact username or email.
module Familiar::EventPeople
  module_function

  def find(user, name)
    said = name.to_s.squish.downcase
    return if said.blank?

    people = user.known_people.to_a
    exact  = people.find { |person| names_for(person, user).include?(said) }
    exact || first_named(people, user, said) || account(user, said)
  end

  def names_for(person, viewer)
    [PersonNames.for(person, viewer: viewer), person.nickname, person.username, person.email].compact_blank.map(&:downcase)
  end

  # "Mara" for "Mara Chen", as long as she's the only one.
  def first_named(people, user, said)
    found = people.select { |person| names_for(person, user).any? { |name| name.split.first == said } }
    found.first if found.one?
  end

  def account(user, said)
    found = said.include?("@") ? User.by_email(said).first : User.by_username(said).first
    found unless found&.id == user.id
  end
end
