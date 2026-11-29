require "spec"
require "../src/context_pack_planner"

HEAD = "doc_id,tokens,priority\n"

def run_cli(args : Array(String)) : {Int32, String, String}
  so = IO::Memory.new
  se = IO::Memory.new
  code = ContextPackPlanner.cli(args, so, se)
  {code, so.to_s, se.to_s}
end

def plan_of(csv : String, budget : Int64)
  ContextPackPlanner.plan(ContextPackPlanner.read_docs(csv), budget)
end

describe ContextPackPlanner do
  it "packs the sample by hand: budget 1000" do
    # order: doc-a (5), doc-c (4, 200), doc-b (4, 450), doc-d (3), doc-e (2), doc-f (1)
    # 300 -> 500 -> 950; doc-d needs 400 with 50 left; doc-e needs 150 with 50 left; doc-f 40 fits -> 990
    p = plan_of(File.read("sample.csv"), 1000_i64)
    p.included.map(&.doc.id).should eq ["doc-a", "doc-c", "doc-b", "doc-f"]
    p.included.map(&.running).should eq [300, 500, 950, 990]
    p.skipped.map(&.doc.id).should eq ["doc-d", "doc-e"]
    p.skipped.map(&.reason).should eq ["does not fit: needs 400, 50 left", "does not fit: needs 150, 50 left"]
    p.used.should eq 990
    p.left.should eq 10
    p.share_used.should eq 99.0
    p.highest_skipped.not_nil!.id.should eq "doc-d"
  end

  it "renders the sample totals" do
    text = ContextPackPlanner.render(plan_of(File.read("sample.csv"), 1000_i64))
    text.should contain "doc-f   1         40      990\n"
    text.should contain "doc-d   3         400     does not fit: needs 400, 50 left\n"
    text.should contain "budget: 1000 tokens\ntokens used: 990\ntokens left: 10\nshare of budget used: 99.0%\n"
    text.should contain "documents included: 4\ndocuments skipped: 2\nhighest priority skipped: doc-d (priority 3)\n"
  end

  it "breaks ties by tokens, then doc_id" do
    csv = HEAD + "b,10,1\na,10,1\nc,5,1\n"
    plan_of(csv, 100_i64).included.map(&.doc.id).should eq ["c", "a", "b"]
  end

  it "keeps going after a document that does not fit" do
    csv = HEAD + "big,90,9\nmid,20,5\nsmall,10,1\n"
    p = plan_of(csv, 100_i64)
    p.included.map(&.doc.id).should eq ["big", "small"]
    p.skipped.map(&.doc.id).should eq ["mid"]
    p.left.should eq 0
  end

  it "accepts a document that exactly fills the budget and negative priorities" do
    p = plan_of(HEAD + "a,100,-3\n", 100_i64)
    p.included.size.should eq 1
    p.skipped.size.should eq 0
    p.share_used.should eq 100.0
  end

  it "reports nothing skipped when everything fits" do
    text = ContextPackPlanner.render(plan_of(HEAD + "a,10,1\n", 100_i64))
    text.should contain "skipped\nnone\n"
    text.should contain "highest priority skipped: none\n"
  end

  it "handles a budget smaller than every document" do
    p = plan_of(HEAD + "a,10,1\n", 5_i64)
    p.included.should be_empty
    p.used.should eq 0
    ContextPackPlanner.render(p).should contain "included (in the order added)\nnone\n"
  end

  it "rejects bad numbers and names the row" do
    expect_raises(ArgumentError, "row 3 (doc b): tokens must be a whole number above 0, found \"x\"") do
      ContextPackPlanner.read_docs(HEAD + "a,1,1\nb,x,1\n")
    end
    expect_raises(ArgumentError, "row 2 (doc a): tokens must be a whole number above 0, found \"0\"") do
      ContextPackPlanner.read_docs(HEAD + "a,0,1\n")
    end
    expect_raises(ArgumentError, "row 2 (doc a): priority must be a whole number, found \"high\"") do
      ContextPackPlanner.read_docs(HEAD + "a,1,high\n")
    end
  end

  it "rejects duplicate ids, missing columns, an empty file and no rows" do
    expect_raises(ArgumentError, "row 3: duplicate doc_id a") { ContextPackPlanner.read_docs(HEAD + "a,1,1\na,2,2\n") }
    expect_raises(ArgumentError, "missing column(s): priority") { ContextPackPlanner.read_docs("doc_id,tokens\na,1\n") }
    expect_raises(ArgumentError, "the file is empty") { ContextPackPlanner.read_docs("") }
    expect_raises(ArgumentError, "no data rows") { ContextPackPlanner.read_docs(HEAD) }
  end

  it "reads quoted ids with commas" do
    docs = ContextPackPlanner.read_docs(HEAD + "\"a, b\",5,1\n")
    docs.first.id.should eq "a, b"
  end

  describe ".cli" do
    it "prints the sample and exits 0" do
      code, out, err = run_cli(["sample.csv", "--budget", "1000"])
      code.should eq 0
      err.should eq ""
      out.should contain "tokens used: 990"
    end

    it "accepts --budget=value" do
      code, out, _ = run_cli(["sample.csv", "--budget=500"])
      code.should eq 0
      # 300, then 200 = 500; everything else skipped
      out.should contain "tokens used: 500\ntokens left: 0\nshare of budget used: 100.0%\n"
    end

    it "exits 1 when --budget is missing or bad" do
      code, _, err = run_cli(["sample.csv"])
      code.should eq 1
      err.should contain "--budget is required"
      run_cli(["sample.csv", "--budget", "0"])[0].should eq 1
      run_cli(["sample.csv", "--budget", "abc"])[0].should eq 1
      run_cli(["sample.csv", "--budget"])[0].should eq 1
      run_cli(["sample.csv", "--bogus", "1"])[0].should eq 1
    end

    it "exits 1 with a message for a missing file" do
      code, out, err = run_cli(["no-such-file.csv", "--budget", "10"])
      code.should eq 1
      out.should eq ""
      err.should contain "error:"
    end

    it "shows usage with exit 2 when there are no arguments" do
      code, _, err = run_cli([] of String)
      code.should eq 2
      err.should contain "usage: context-pack-planner"
    end
  end
end
