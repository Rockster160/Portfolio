require "rails_helper"

RSpec.describe LabelPrinter::Job do
  let(:canvas) { QrLabel.canvas("rdjn.me/t/191", title: "Familiar Print Test") }
  let(:job) { described_class.bytes(canvas) }

  def bit(bitmap, x, y)
    bitmap.getbyte((y * 72) + (x / 8))[7 - (x % 8)]
  end

  it "frames one full-width page in the commands that place the sticker", :aggregate_failures do
    expect(job.byteslice(0, 17).unpack1("H*")).to eq("1f110a1f1121011b401d763000" + "4800f000")
    expect(job.byteslice(-7, 7).unpack1("H*")).to eq("1ff005001f1122")
    expect(job.bytesize).to eq(17 + (72 * 240) + 7)
  end

  it "keeps ink off the backing on both sides of the 40mm sticker", :aggregate_failures do
    bitmap = described_class.bitmap(canvas)
    inked = (0...576).select { |x| (0...240).any? { |y| bit(bitmap, x, y) == 1 } }

    expect(inked.min).to be >= 240
    expect(inked.max).to be <= 559
  end

  it "turns the card so its top prints along the machine's right" do
    flipped = ChunkyPNG::Image.new(canvas.width, canvas.height, ChunkyPNG::Color::WHITE)
    flipped[0, 0] = ChunkyPNG::Color::BLACK
    bitmap = described_class.bitmap(flipped)

    expect(bit(bitmap, 559, 0)).to eq(1)
  end
end
