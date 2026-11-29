# Pack documents into a token budget, highest priority first. Greedy packing
# is a rule of thumb: it is deterministic and easy to read, but it is not an
# optimal selection. Token counts are your own estimates.
module ContextPackPlanner
  VERSION = "1.0.0"

  REQUIRED = %w(doc_id tokens priority)

  struct Doc
    getter id : String
    getter tokens : Int64
    getter priority : Int64

    def initialize(@id, @tokens, @priority)
    end
  end

  struct Included
    getter doc : Doc
    getter running : Int64

    def initialize(@doc, @running)
    end
  end

  struct Skipped
    getter doc : Doc
    getter left : Int64

    def initialize(@doc, @left)
    end

    def reason : String
      "does not fit: needs #{doc.tokens}, #{left} left"
    end
  end

  struct Plan
    getter budget : Int64
    getter included : Array(Included)
    getter skipped : Array(Skipped)

    def initialize(@budget, @included, @skipped)
    end

    def used : Int64
      included.empty? ? 0_i64 : included.last.running
    end

    def left : Int64
      budget - used
    end

    def share_used : Float64
      100.0 * used / budget
    end

    # The first skipped document in packing order has the highest priority.
    def highest_skipped : Doc?
      skipped.empty? ? nil : skipped.first.doc
    end
  end

  # Small CSV reader: comma separated, double quoted fields may hold commas,
  # line breaks and "" for a quote mark. Returns rows of raw cell strings.
  def self.parse_csv(text : String) : Array(Array(String))
    chars = text.lstrip('﻿').chars
    rows = [] of Array(String)
    row = [] of String
    buf = [] of Char
    in_quotes = false
    closed = false # a quoted cell just ended
    seen = false   # the current row has any content
    i = 0
    while i < chars.size
      c = chars[i]
      if in_quotes
        if c == '"'
          if i + 1 < chars.size && chars[i + 1] == '"'
            buf << '"'
            i += 1
          else
            in_quotes = false
            closed = true
          end
        else
          buf << c
        end
      elsif c == '"'
        if closed || !buf.all?(&.whitespace?)
          raise ArgumentError.new("malformed CSV: unexpected quote mark in a cell")
        end
        buf.clear
        in_quotes = true
        seen = true
      elsif c == ','
        row << buf.join
        buf.clear
        closed = false
        seen = true
      elsif c == '\n' || c == '\r'
        i += 1 if c == '\r' && i + 1 < chars.size && chars[i + 1] == '\n'
        if seen || !buf.empty?
          row << buf.join
          rows << row
        end
        row = [] of String
        buf.clear
        closed = false
        seen = false
      else
        if closed && !c.whitespace?
          raise ArgumentError.new("malformed CSV: text after a closing quote mark")
        end
        buf << c unless closed
        seen = true if !c.whitespace?
      end
      i += 1
    end
    raise ArgumentError.new("malformed CSV: a quoted cell is never closed") if in_quotes
    if seen || !buf.empty?
      row << buf.join
      rows << row
    end
    rows
  end

  def self.read_docs(text : String) : Array(Doc)
    rows = parse_csv(text)
    raise ArgumentError.new("the file is empty") if rows.empty?
    header = rows.first.map { |h| h.strip.downcase }
    missing = REQUIRED.reject { |c| header.includes?(c) }
    raise ArgumentError.new("missing column(s): #{missing.join(", ")}") unless missing.empty?
    id_at = header.index("doc_id").not_nil!
    tok_at = header.index("tokens").not_nil!
    pri_at = header.index("priority").not_nil!

    docs = [] of Doc
    seen = Set(String).new
    rows.each_with_index do |row, i|
      next if i == 0
      next if row.all?(&.strip.empty?)
      n = i + 1
      if row.size != header.size
        raise ArgumentError.new("row #{n}: expected #{header.size} cells, found #{row.size}")
      end
      id = row[id_at].strip
      raise ArgumentError.new("row #{n}: doc_id is empty") if id.empty?
      tt = row[tok_at].strip
      tokens = tt.to_i64?
      unless tokens && tokens > 0
        raise ArgumentError.new("row #{n} (doc #{id}): tokens must be a whole number above 0, found \"#{tt}\"")
      end
      pt = row[pri_at].strip
      priority = pt.to_i64? || raise ArgumentError.new("row #{n} (doc #{id}): priority must be a whole number, found \"#{pt}\"")
      raise ArgumentError.new("row #{n}: duplicate doc_id #{id}") if seen.includes?(id)
      seen << id
      docs << Doc.new(id, tokens, priority)
    end
    raise ArgumentError.new("no data rows") if docs.empty?
    docs
  end

  # Sort by priority (high first), then tokens (small first), then doc_id.
  # Add each document that still fits; skip the rest and keep going.
  def self.plan(docs : Array(Doc), budget : Int64) : Plan
    raise ArgumentError.new("budget must be a whole number above 0") unless budget > 0
    ordered = docs.sort_by { |d| {-d.priority, d.tokens, d.id} }
    included = [] of Included
    skipped = [] of Skipped
    used = 0_i64
    ordered.each do |d|
      left = budget - used
      if d.tokens <= left
        used += d.tokens
        included << Included.new(d, used)
      else
        skipped << Skipped.new(d, left)
      end
    end
    Plan.new(budget, included, skipped)
  end

  def self.table(rows : Array(Array(String))) : String
    widths = rows.first.size.times.map { |c| rows.max_of { |r| r[c].size } }.to_a
    String.build do |io|
      rows.each do |r|
        io << r.each_with_index.map { |cell, c| cell.ljust(widths[c]) }.join("  ").rstrip << "\n"
      end
    end
  end

  def self.render(plan : Plan) : String
    String.build do |io|
      io << "included (in the order added)\n"
      if plan.included.empty?
        io << "none\n"
      else
        rows = [["doc_id", "priority", "tokens", "running total"]]
        plan.included.each { |x| rows << [x.doc.id, x.doc.priority.to_s, x.doc.tokens.to_s, x.running.to_s] }
        io << table(rows)
      end
      io << "\nskipped\n"
      if plan.skipped.empty?
        io << "none\n"
      else
        rows = [["doc_id", "priority", "tokens", "reason"]]
        plan.skipped.each { |x| rows << [x.doc.id, x.doc.priority.to_s, x.doc.tokens.to_s, x.reason] }
        io << table(rows)
      end
      io << "\n"
      io << "budget: " << plan.budget << " tokens\n"
      io << "tokens used: " << plan.used << "\n"
      io << "tokens left: " << plan.left << "\n"
      io << "share of budget used: " << ("%.1f%%" % plan.share_used) << "\n"
      io << "documents included: " << plan.included.size << "\n"
      io << "documents skipped: " << plan.skipped.size << "\n"
      if h = plan.highest_skipped
        io << "highest priority skipped: " << h.id << " (priority " << h.priority << ")\n"
      else
        io << "highest priority skipped: none\n"
      end
    end
  end

  USAGE = "usage: context-pack-planner docs.csv --budget 1000\n" \
          "CSV columns: doc_id, tokens, priority. The budget is set by you and the token counts are your own estimates; greedy packing is a rule of thumb, not an optimal selection. " \
          "More: https://www.onegtmlab.dev/glossary/context-engineering"

  # Command line entry. Returns the exit code: 0 ok, 1 bad input or file, 2 usage.
  def self.cli(args : Array(String), stdout : IO, stderr : IO) : Int32
    if args.empty? || args.includes?("-h") || args.includes?("--help")
      stderr.puts USAGE
      return 2
    end
    path = nil
    budget_text = nil
    i = 0
    while i < args.size
      a = args[i]
      if a.starts_with?("--")
        name, eq, val = a.partition("=")
        unless name == "--budget"
          stderr.puts "error: unknown option #{name}"
          return 1
        end
        if eq.empty?
          i += 1
          if i >= args.size
            stderr.puts "error: option --budget needs a value"
            return 1
          end
          val = args[i]
        end
        budget_text = val
      elsif path.nil?
        path = a
      else
        stderr.puts "error: unexpected argument #{a}"
        return 1
      end
      i += 1
    end
    if path.nil?
      stderr.puts "error: no CSV file given"
      return 1
    end
    if budget_text.nil?
      stderr.puts "error: --budget is required (a whole number of tokens above 0)"
      return 1
    end
    begin
      budget = budget_text.strip.to_i64?
      unless budget && budget > 0
        raise ArgumentError.new("--budget must be a whole number above 0, found \"#{budget_text}\"")
      end
      docs = read_docs(File.read(path.not_nil!))
      result = plan(docs, budget)
    rescue ex : ArgumentError | File::Error
      stderr.puts "error: #{ex.message}"
      return 1
    end
    stdout.print render(result)
    0
  end
end
