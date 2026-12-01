module JilDrafts
  # A line diff of two versions of a task's code, for the approval card:
  # `[[:same | :added | :removed, line], ...]` in reading order.
  #
  # A plain longest-common-subsequence table. Tasks run to a few hundred lines
  # at most, and the only diff gem in the bundle is rspec's, which production
  # doesn't install.
  module Diff
    module_function

    def lines(before, after)
      old_lines = before.to_s.lines.map(&:chomp)
      new_lines = after.to_s.lines.map(&:chomp)
      table = lcs_table(old_lines, new_lines)
      walk(table, old_lines, new_lines)
    end

    # table[i][j] is the length of the longest common run of old_lines[i..]
    # and new_lines[j..], filled from the end.
    def lcs_table(old_lines, new_lines)
      table = Array.new(old_lines.length + 1) { Array.new(new_lines.length + 1, 0) }
      (old_lines.length - 1).downto(0) { |i|
        (new_lines.length - 1).downto(0) { |j|
          table[i][j] = (
            if old_lines[i] == new_lines[j]
              table[i + 1][j + 1] + 1
            else
              [table[i + 1][j], table[i][j + 1]].max
            end
          )
        }
      }
      table
    end

    def walk(table, old_lines, new_lines)
      i = 0
      j = 0
      out = []
      while i < old_lines.length && j < new_lines.length
        if old_lines[i] == new_lines[j]
          out << [:same, old_lines[i]]
          i += 1
          j += 1
        elsif table[i + 1][j] >= table[i][j + 1]
          out << [:removed, old_lines[i]]
          i += 1
        else
          out << [:added, new_lines[j]]
          j += 1
        end
      end
      out.concat(old_lines[i..].map { |text| [:removed, text] })
      out.concat(new_lines[j..].map { |text| [:added, text] })
    end

    # The changed lines with a few unchanged ones around each, the rest folded
    # into a count: `[:gap, n]`.
    def hunks(rows, context: 3)
      keep = Array.new(rows.length, false)
      rows.each_with_index { |(kind, _text), index|
        next if kind == :same

        ((index - context)..(index + context)).each { |near| keep[near] = true if near.between?(0, rows.length - 1) }
      }
      out = []
      skipped = 0
      rows.each_with_index { |row, index|
        if keep[index]
          out << [:gap, skipped] if skipped.positive?
          skipped = 0
          out << row
        else
          skipped += 1
        end
      }
      out << [:gap, skipped] if skipped.positive?
      out
    end
  end
end
