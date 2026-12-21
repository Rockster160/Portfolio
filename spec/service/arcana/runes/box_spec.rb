require "rails_helper"

RSpec.describe Arcana::Runes::Box do
  let(:user) { create(:user) }
  let(:other) { create(:user) }
  let!(:yoga) { create(:box, user: user, name: "Yoga Room", created_at: 3.days.ago) }
  let!(:photo) { create(:box, user: user, name: "Photography", parent_key: yoga.param_key, created_at: 1.day.ago) }
  let!(:theirs) { create(:box, user: other, name: "Garage", created_at: 1.hour.ago) }

  def cast(code)
    ::Arcana.cast(user, code, {})
  end

  def var(casting, name) = casting.ctx.dig(:vars, name, :value)

  it "validates" do
    code = <<~ARCANA
      newest = Box.newest()::Box
      parent = newest.parent()::Box
      up_top = newest.topLevel()::Boolean
      handle = newest.id()::String
      found = Box.find(handle)::Box
      made = Box.create("Camera bag", parent, "Small Cosco Bin", "")::Box
      where = made.location()::String
      a1 = Familiar.label("box", handle, "", "me")::Boolean
    ARCANA
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  it "finds the box filed most recently in their own inventory, and what it's in" do
    casting = cast(
      <<~ARCANA,
        newest = Box.newest()::Box
        name = newest.name()::String
        parent = newest.parent()::Box
        parent_name = parent.name()::String
        up_top = newest.topLevel()::Boolean
        parent_up_top = parent.topLevel()::Boolean
      ARCANA
    )

    expect(var(casting, :name)).to eq("Photography")
    expect(var(casting, :parent_name)).to eq("Yoga Room")
    expect(var(casting, :up_top)).to be(false)
    expect(var(casting, :parent_up_top)).to be(true)
  end

  it "has no parent for a box at the top level" do
    photo.destroy!
    casting = cast(
      <<~ARCANA,
        newest = Box.newest()::Box
        parent = newest.parent()::Box
        parent_name = parent.name()::String
      ARCANA
    )

    expect(var(casting, :parent)).to be_nil
    expect(var(casting, :parent_name)).to be_blank
  end

  it "files a box inside another with quick notes, answering with its handle" do
    casting = cast(
      <<~ARCANA,
        inside = Box.find("#{yoga.param_key}")::Box
        made = Box.create("Camera bag", inside, "Small Cosco Bin", "")::Box
        handle = made.id()::String
        where = made.location()::String
      ARCANA
    )

    made = user.boxes.find_by!(name: "Camera bag")
    expect(made.parent_key).to eq(yoga.param_key)
    expect(made.notes).to eq("Small Cosco Bin")
    expect(made.description).to be_nil
    expect(var(casting, :handle)).to eq(made.param_key)
    expect(var(casting, :where)).to include("Yoga Room")
  end

  it "files at the top level when told nothing about where" do
    cast(%(made = Box.create("Loose", "", "", "")::Box))

    expect(user.boxes.find_by!(name: "Loose").parent_key).to be_nil
  end

  it "never reaches someone else's boxes" do
    casting = cast(
      <<~ARCANA,
        found = Box.find("#{theirs.param_key}")::Box
        by_name = Box.find("Garage")::Box
      ARCANA
    )

    expect(var(casting, :found)).to be_nil
    expect(var(casting, :by_name)).to be_nil
  end

  it "files into a box shared with them as part of its owner's inventory, and not into one to look at" do
    ChoreHousehold.create!(name: "Home", owner_user: other).memberships.create!(user: user)
    code = <<~ARCANA
      found = Box.find("Garage")::Box
      made = Box.create("Rake", found, "", "")::Box
    ARCANA

    cast(code)
    expect(theirs.boxes.pluck(:name, :user_id)).to eq([["Rake", other.id]])

    other.reload.update!(household_box_access: :viewer)
    cast(code)
    expect(theirs.boxes.reload.count).to eq(1)
  end
end
