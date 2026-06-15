# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe QueSchema::SchemaDumper do
  let(:connection) { double("connection") }

  let(:dumper_class) do
    mod = described_class
    Class.new do
      prepend mod

      attr_accessor :connection

      def initialize(connection)
        @connection = connection
      end

      def tables(stream)
        stream.puts "  # original tables output"
      end

      def table(table_name, stream)
        stream.puts "  create_table \"#{table_name}\", force: :cascade do |t|"
        stream.puts "  end"
      end

      def ignored?(table_name)
        false
      end

      private :tables, :table, :ignored?
    end
  end

  let(:dumper) { dumper_class.new(connection) }

  def stub_postgresql!
    allow(connection).to receive(:adapter_name).and_return("PostgreSQL")
    allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(true)
  end

  describe "#tables" do
    context "when PostgreSQL with que_jobs" do
      before do
        stub_postgresql!
        allow(connection).to receive(:table_exists?).with("que_jobs").and_return(true)
        allow(connection).to receive(:execute).and_return([{"comment" => "7"}])
      end

      it "emits que_define_schema before tables" do
        stream = StringIO.new
        dumper.send(:tables, stream)
        output = stream.string

        expect(output).to include("que_define_schema(version: 7)")
        expect(output).to include("# original tables output")
        expect(output.index("que_define_schema")).to be < output.index("original tables")
      end
    end

    context "when PostgreSQL without que_jobs" do
      before do
        stub_postgresql!
        allow(connection).to receive(:table_exists?).with("que_jobs").and_return(false)
      end

      it "does not emit que_define_schema" do
        stream = StringIO.new
        dumper.send(:tables, stream)
        expect(stream.string).not_to include("que_define_schema")
      end
    end

    context "when not PostgreSQL" do
      before do
        allow(connection).to receive(:adapter_name).and_return("SQLite")
        allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(true)
      end

      it "does not emit que_define_schema" do
        stream = StringIO.new
        dumper.send(:tables, stream)
        expect(stream.string).not_to include("que_define_schema")
      end
    end

    context "when comment is nil" do
      before do
        stub_postgresql!
        allow(connection).to receive(:table_exists?).with("que_jobs").and_return(true)
        allow(connection).to receive(:execute).and_return([{"comment" => nil}])
      end

      it "does not emit que_define_schema when version is 0" do
        stream = StringIO.new
        dumper.send(:tables, stream)
        expect(stream.string).not_to include("que_define_schema")
      end
    end
  end

  describe "#table" do
    context "when PostgreSQL" do
      before { stub_postgresql! }

      it "suppresses que_* tables" do
        stream = StringIO.new
        dumper.send(:table, "que_jobs", stream)
        expect(stream.string).to be_empty
      end

      it "suppresses que_lockers" do
        stream = StringIO.new
        dumper.send(:table, "que_lockers", stream)
        expect(stream.string).to be_empty
      end

      it "suppresses que_values" do
        stream = StringIO.new
        dumper.send(:table, "que_values", stream)
        expect(stream.string).to be_empty
      end

      it "does not suppress tables from other que_* gems" do
        stream = StringIO.new
        dumper.send(:table, "que_scheduler_audit", stream)
        expect(stream.string).to include('create_table "que_scheduler_audit"')
      end

      it "does not suppress non-que tables" do
        stream = StringIO.new
        dumper.send(:table, "users", stream)
        expect(stream.string).to include('create_table "users"')
      end
    end

    context "when not PostgreSQL" do
      before do
        allow(connection).to receive(:adapter_name).and_return("SQLite")
        allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(true)
      end

      it "does not suppress que_* tables" do
        stream = StringIO.new
        dumper.send(:table, "que_jobs", stream)
        expect(stream.string).to include('create_table "que_jobs"')
      end
    end
  end

  describe "#ignored?" do
    context "when PostgreSQL" do
      before { stub_postgresql! }

      it "ignores Que-managed tables so they leave no separator behind" do
        expect(dumper.send(:ignored?, "que_jobs")).to be true
      end

      it "delegates non-que tables to super" do
        expect(dumper.send(:ignored?, "users")).to be false
      end
    end

    context "when not PostgreSQL" do
      before do
        allow(connection).to receive(:adapter_name).and_return("SQLite")
        allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(true)
      end

      it "does not ignore que_* tables" do
        expect(dumper.send(:ignored?, "que_jobs")).to be false
      end
    end
  end

  describe "#foreign_keys" do
    context "when PostgreSQL" do
      before { stub_postgresql! }

      it "suppresses foreign keys on que_jobs" do
        stream = StringIO.new
        dumper.send(:foreign_keys, "que_jobs", stream)
        expect(stream.string).to be_empty
      end

      it "passes app tables through to super" do
        stream = StringIO.new
        expect { dumper.send(:foreign_keys, "users", stream) }
          .to raise_error(NoMethodError, /super/)
        # Raises because the test double has no real superclass —
        # confirms the method delegates rather than suppressing.
      end
    end
  end

  describe "#que_function? (private)" do
    it "returns true for Que-managed functions" do
      %w[que_validate_tags que_determine_job_state que_job_notify que_state_notify].each do |name|
        expect(dumper.send(:que_function?, name)).to be true
      end
    end

    it "returns false for functions from other que_* gems" do
      expect(dumper.send(:que_function?, "que_scheduler_check_job_exists")).to be false
      expect(dumper.send(:que_function?, "que_scheduler_prevent_job_deletion")).to be false
    end
  end

  describe "#que_trigger? (private)" do
    it "returns true for Que-managed triggers" do
      expect(dumper.send(:que_trigger?, "que_job_notify")).to be true
      expect(dumper.send(:que_trigger?, "que_state_notify")).to be true
    end

    it "returns false for triggers from other que_* gems" do
      expect(dumper.send(:que_trigger?, "que_scheduler_prevent_job_deletion_trigger")).to be false
    end
  end

  describe "#functions (private)" do
    let(:que_fn) { double("function", name: "que_job_notify", to_schema: "  create_function :que_job_notify") }
    let(:app_fn) { double("function", name: "my_app_function", to_schema: "  create_function :my_app_function") }
    let(:scheduler_fn) { double("function", name: "que_scheduler_check_job_exists", to_schema: "  create_function :que_scheduler_check_job_exists") }

    before do
      stub_postgresql!
      stub_const("Fx", double("Fx", database: double(functions: [que_fn, app_fn, scheduler_fn])))
    end

    it "filters out Que-managed functions" do
      stream = StringIO.new
      dumper.send(:functions, stream)
      output = stream.string

      expect(output).not_to include("que_job_notify")
      expect(output).to include("my_app_function")
      expect(output).to include("que_scheduler_check_job_exists")
    end
  end

  describe "#triggers (private)" do
    let(:que_trigger) { double("trigger", name: "que_job_notify", to_schema: "  create_trigger :que_job_notify") }
    let(:app_trigger) { double("trigger", name: "que_scheduler_prevent_job_deletion_trigger", to_schema: "  create_trigger :que_scheduler_prevent_job_deletion_trigger") }

    before do
      stub_postgresql!
      stub_const("Fx", double("Fx", database: double(triggers: [que_trigger, app_trigger])))
    end

    it "filters out Que-managed triggers" do
      stream = StringIO.new
      dumper.send(:triggers, stream)
      output = stream.string

      expect(output).not_to include("que_job_notify")
      expect(output).to include("que_scheduler_prevent_job_deletion_trigger")
    end
  end

  describe "#que_table? (private)" do
    it "returns true for Que-managed tables" do
      expect(dumper.send(:que_table?, "que_jobs")).to be true
      expect(dumper.send(:que_table?, "que_lockers")).to be true
      expect(dumper.send(:que_table?, "que_values")).to be true
    end

    it "returns false for tables from other que_* gems" do
      expect(dumper.send(:que_table?, "que_scheduler_audit")).to be false
      expect(dumper.send(:que_table?, "que_scheduler_audit_enqueued")).to be false
    end

    it "returns false for non-que tables" do
      expect(dumper.send(:que_table?, "users")).to be false
      expect(dumper.send(:que_table?, "queue_items")).to be false
    end
  end

  context "when que-scheduler is present" do
    before do
      stub_const("Que::Scheduler::Migrations", double("Migrations"))
    end

    describe "#que_table?" do
      it "suppresses que_scheduler tables" do
        expect(dumper.send(:que_table?, "que_scheduler_audit")).to be true
        expect(dumper.send(:que_table?, "que_scheduler_audit_enqueued")).to be true
      end

      it "still suppresses core que tables" do
        expect(dumper.send(:que_table?, "que_jobs")).to be true
      end

      it "does not suppress non-que tables" do
        expect(dumper.send(:que_table?, "users")).to be false
      end
    end

    describe "#que_function?" do
      it "suppresses que_scheduler functions" do
        expect(dumper.send(:que_function?, "que_scheduler_check_job_exists")).to be true
        expect(dumper.send(:que_function?, "que_scheduler_prevent_job_deletion")).to be true
      end

      it "still suppresses core que functions" do
        expect(dumper.send(:que_function?, "que_job_notify")).to be true
      end
    end

    describe "#que_trigger?" do
      it "suppresses que_scheduler triggers" do
        expect(dumper.send(:que_trigger?, "que_scheduler_prevent_job_deletion_trigger")).to be true
      end

      it "still suppresses core que triggers" do
        expect(dumper.send(:que_trigger?, "que_job_notify")).to be true
      end
    end

    describe "#table" do
      before { stub_postgresql! }

      it "suppresses que_scheduler_audit" do
        stream = StringIO.new
        dumper.send(:table, "que_scheduler_audit", stream)
        expect(stream.string).to be_empty
      end
    end

    describe "#functions" do
      before do
        stub_postgresql!
        stub_const("Fx", double("Fx", database: double(functions: [
          double("function", name: "que_scheduler_check_job_exists", to_schema: "  create_function :que_scheduler_check_job_exists"),
          double("function", name: "my_app_function", to_schema: "  create_function :my_app_function")
        ])))
      end

      it "filters out que_scheduler functions" do
        stream = StringIO.new
        dumper.send(:functions, stream)
        output = stream.string

        expect(output).not_to include("que_scheduler_check_job_exists")
        expect(output).to include("my_app_function")
      end
    end

    describe "#triggers" do
      before do
        stub_postgresql!
        stub_const("Fx", double("Fx", database: double(triggers: [
          double("trigger", name: "que_scheduler_prevent_job_deletion_trigger", to_schema: "  create_trigger :que_scheduler_prevent_job_deletion_trigger"),
          double("trigger", name: "my_app_trigger", to_schema: "  create_trigger :my_app_trigger")
        ])))
      end

      it "filters out que_scheduler triggers" do
        stream = StringIO.new
        dumper.send(:triggers, stream)
        output = stream.string

        expect(output).not_to include("que_scheduler_prevent_job_deletion_trigger")
        expect(output).to include("my_app_trigger")
      end
    end

    describe "#foreign_keys" do
      before { stub_postgresql! }

      it "suppresses foreign keys on que_scheduler tables" do
        stream = StringIO.new
        dumper.send(:foreign_keys, "que_scheduler_audit_enqueued", stream)
        expect(stream.string).to be_empty
      end

      it "suppresses foreign keys on core que tables" do
        stream = StringIO.new
        dumper.send(:foreign_keys, "que_jobs", stream)
        expect(stream.string).to be_empty
      end
    end
  end

  describe "#que_schema_version (private)" do
    it "returns the version from the table comment" do
      allow(connection).to receive(:table_exists?).with("que_jobs").and_return(true)
      allow(connection).to receive(:execute).and_return([{"comment" => "7"}])
      expect(dumper.send(:que_schema_version)).to eq(7)
    end

    it "returns nil when que_jobs does not exist" do
      allow(connection).to receive(:table_exists?).with("que_jobs").and_return(false)
      expect(dumper.send(:que_schema_version)).to be_nil
    end

    it "returns 0 when comment is nil" do
      allow(connection).to receive(:table_exists?).with("que_jobs").and_return(true)
      allow(connection).to receive(:execute).and_return([{"comment" => nil}])
      expect(dumper.send(:que_schema_version)).to eq(0)
    end

    it "returns 0 when no rows returned" do
      allow(connection).to receive(:table_exists?).with("que_jobs").and_return(true)
      allow(connection).to receive(:execute).and_return([])
      expect(dumper.send(:que_schema_version)).to eq(0)
    end

    it "handles symbol key for comment" do
      allow(connection).to receive(:table_exists?).with("que_jobs").and_return(true)
      allow(connection).to receive(:execute).and_return([{comment: "7"}])
      expect(dumper.send(:que_schema_version)).to eq(7)
    end
  end

  describe "#postgresql? (private)" do
    it "returns true for PostgreSQL" do
      allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(true)
      allow(connection).to receive(:adapter_name).and_return("PostgreSQL")
      expect(dumper.send(:postgresql?)).to be true
    end

    it "returns false for non-PostgreSQL" do
      allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(true)
      allow(connection).to receive(:adapter_name).and_return("SQLite")
      expect(dumper.send(:postgresql?)).to be false
    end

    it "returns false when adapter_name is not available" do
      allow(connection).to receive(:respond_to?).with(:adapter_name).and_return(false)
      expect(dumper.send(:postgresql?)).to be false
    end
  end
end
