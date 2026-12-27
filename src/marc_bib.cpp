//! DuckDB binding for the BibTeX/BibLaTeX core (src/core/bibtex.cpp):
//!   marc_biblatex(leader, fields) -> VARCHAR   one record as BibLaTeX text
//!   marc_bibtex(leader, fields)   -> VARCHAR   one record as BibTeX text
//!   read_bib(path, ...)           â one row per entry, nested fields column
//!
//! The scalars take the record as (leader, fields), the same shape marc_spec
//! and marc_validate_avram take, so a row of read_marc feeds them directly.
//! read_bib is a whole-file text reader like read_marcjson and read_alephseq:
//! each glob match is one work unit, read fully and parsed with
//! marc::ParseBib, and rows carry the nested shape read_marc emits
//! (record_no, file, control_number, leader, fields).  Registration lives in
//! its own RegisterMarcBib so this file stays isolated from marc_scalars.cpp
//! and marc_extension.cpp; LoadInternal calls it next to the other
//! RegisterMarc* entry points.

#include "marc21_extension.hpp"
#include "marc/compat.hpp"

#include "duckdb.hpp"
#include "duckdb/common/file_system.hpp"
#include "duckdb/common/gzip_file_system.hpp"
#include "duckdb/main/extension/extension_loader.hpp"
#include "duckdb/main/settings.hpp"

#include "marc/core.hpp"
#include "marc/bibtex.hpp"

#include <algorithm>
#include <atomic>
#include <deque>

namespace duckdb {
namespace {

constexpr idx_t READ_CHUNK = 1ULL << 16;

static bool HasGzExtension(const string &path) {
	return StringUtil::EndsWith(StringUtil::Lower(path), ".gz");
}

// ---------------------------------------------------------------------------
// marc_biblatex / marc_bibtex
// ---------------------------------------------------------------------------

constexpr char BIBLATEX_NAME[] = "marc_biblatex";
constexpr char BIBTEX_NAME[] = "marc_bibtex";

template <marc::BibDialect DIALECT, const char *FN_NAME>
static void BibExec(DataChunk &args, ExpressionState &, Vector &result) {
	for (idx_t i = 0; i < args.size(); i++) {
		auto leader = args.data[0].GetValue(i);
		auto fields = args.data[1].GetValue(i);
		if (fields.IsNull()) {
			result.SetValue(i, Value(LogicalType::VARCHAR));
			continue;
		}
		try {
			auto rec = MarcValuesToRecord(leader, fields);
			result.SetValue(i, Value(marc::WriteBib(rec, DIALECT)));
		} catch (marc::MarcError &e) {
			throw InvalidInputException("%s: %s", FN_NAME, e.what());
		}
	}
	if (args.AllConstant()) {
		result.SetVectorType(VectorType::CONSTANT_VECTOR);
	}
}

// ---------------------------------------------------------------------------
// read_bib â whole-file text reader, one row per entry
// Columns: 0 record_no, 1 file, 2 control_number, 3 leader, 4 fields
// ---------------------------------------------------------------------------

struct BibBindData : public TableFunctionData {
	string path;
	bool ignore_errors = false;
};

//! The files one reader invocation covers.
//!
//! Under the v2.0 multi-file framework the reader is a single-file function:
//! the framework has already globbed and hands it one concrete path, so
//! expanding again here would resolve the pattern twice.  On v1.5.x the reader
//! is the multi-file function and does its own expansion.
static vector<string> ExpandBibPaths(ClientContext &context, const string &pattern) {
	vector<string> paths;
	if (!MarcReaderGlobsItself() || !FileSystem::HasGlob(pattern)) {
		paths.push_back(pattern);
		return paths;
	}
	auto &fs = FileSystem::GetFileSystem(context);
	for (auto &info : fs.GlobFiles(pattern, FileGlobOptions::DISALLOW_EMPTY)) {
		paths.push_back(info.path);
	}
	std::sort(paths.begin(), paths.end());
	return paths;
}

//! One whole file, possibly gzipped, through the same byte source the other
//! readers use (the v2.0 external file cache on the plain path).
static string ReadWholeFile(ClientContext &context, const string &path) {
	auto compressed = HasGzExtension(path);
	auto source = make_uniq<MarcByteSource>(context, path, compressed);
	unique_ptr<GZipFileSystem> gzip_; // must outlive the compressed handle
	unique_ptr<FileHandle> handle_;   // set for gzip, which owns its handle
	if (compressed) {
		// The gzip wrapper takes ownership of the handle, so a compressed
		// file is always read through the plain one.
		gzip_ = make_uniq<GZipFileSystem>();
		handle_ = gzip_->OpenCompressedFile(QueryContext(context), source->ReleasePlain(), false);
		source.reset();
	}
	string text;
	char buf[READ_CHUNK];
	while (true) {
		auto n = source ? source->Read(buf, READ_CHUNK) : handle_->Read(buf, READ_CHUNK);
		if (n <= 0) {
			break;
		}
		text.append(buf, static_cast<size_t>(n));
	}
	return text;
}

//! Global state: the glob expansion plus a claim counter, so the entries of
//! several files parse in parallel across scan threads (record_no stays
//! 1-based within each file).
struct BibGlobalState : public GlobalTableFunctionState {
	vector<string> paths;
	vector<column_t> column_ids;
	std::atomic<idx_t> next_path {0};

	idx_t MaxThreads() const override {
		// The scheduler clamps this to the configured thread count.
		return 1ULL << 16;
	}
};

struct BibLocalState : public LocalTableFunctionState {
	string path;
	int64_t record_no = 0;
	std::deque<marc::Record> pending;
};

static unique_ptr<FunctionData> BibBind(ClientContext &context, TableFunctionBindInput &input,
                                        vector<LogicalType> &types, MarcBindNames &names) {
	if (!Settings::Get<EnableExternalAccessSetting>(DBConfig::GetConfig(context))) {
		throw PermissionException("Reading BibTeX files is disabled through configuration");
	}
	auto result = make_uniq<BibBindData>();
	result->path = input.inputs[0].GetValue<string>();
	for (auto &kv : input.named_parameters) {
		if (MarcBindSkips(kv.second)) {
			continue;
		}
		auto name = StringUtil::Lower(MarcName(kv.first));
		if (name == "ignore_errors") {
			result->ignore_errors = kv.second.GetValue<bool>();
		}
	}
	types = {LogicalType::BIGINT, LogicalType::VARCHAR, LogicalType::VARCHAR, LogicalType::VARCHAR,
	         LogicalType::LIST(MarcFieldStructType())};
	names = {"record_no", "file", "control_number", "leader", "fields"};
	return std::move(result);
}

static unique_ptr<GlobalTableFunctionState> BibInitGlobal(ClientContext &context, TableFunctionInitInput &input) {
	auto state = make_uniq<BibGlobalState>();
	state->paths = ExpandBibPaths(context, input.bind_data->Cast<BibBindData>().path);
	state->column_ids = input.column_ids;
	return std::move(state);
}

static unique_ptr<LocalTableFunctionState> BibInitLocal(ExecutionContext &, TableFunctionInitInput &,
                                                         GlobalTableFunctionState *) {
	return make_uniq<BibLocalState>();
}

static void BibScan(ClientContext &context, TableFunctionInput &data, DataChunk &output) {
	auto &bind = data.bind_data->Cast<BibBindData>();
	auto &global = data.global_state->Cast<BibGlobalState>();
	auto &local = data.local_state->Cast<BibLocalState>();

	idx_t n = 0;
	while (n < STANDARD_VECTOR_SIZE) {
		if (local.pending.empty()) {
			// Claim the next file; a parse failure skips the whole file when
			// ignore_errors is set, the way the binary readers skip a record.
			auto idx = global.next_path.fetch_add(1);
			if (idx >= global.paths.size()) {
				break;
			}
			local.path = global.paths[idx];
			local.record_no = 0;
			std::vector<marc::Record> records;
			try {
				records = marc::ParseBib(ReadWholeFile(context, local.path));
			} catch (marc::MarcError &e) {
				if (!bind.ignore_errors) {
					throw InvalidInputException("read_bib: %s: %s", local.path.c_str(), e.what());
				}
				continue;
			}
			for (auto &rec : records) {
				local.pending.push_back(std::move(rec));
			}
			if (local.pending.empty()) {
				continue;
			}
		}
		auto &rec = local.pending.front();
		local.record_no++;
		for (idx_t out_col = 0; out_col < global.column_ids.size(); out_col++) {
			switch (global.column_ids[out_col]) {
			case 0:
				MarcSetValue(output, out_col, n, Value::BIGINT(local.record_no));
				break;
			case 1:
				MarcSetValue(output, out_col, n, Value(local.path));
				break;
			case 2: {
				auto cn = rec.ControlNumber();
				MarcSetValue(output, out_col, n, cn ? Value(*cn) : Value(LogicalType::VARCHAR));
				break;
			}
			case 3:
				MarcSetValue(output, out_col, n, Value(rec.leader));
				break;
			case 4:
				MarcSetValue(output, out_col, n, MarcFieldsToValue(rec));
				break;
			default:
				break;
			}
		}
		local.pending.pop_front();
		n++;
	}
	MarcSetCardinality(output, n);
}

} // namespace

void RegisterMarcBib(ExtensionLoader &loader) {
	auto fields_type = LogicalType::LIST(MarcFieldStructType());

	ScalarFunction biblatex(BIBLATEX_NAME, {LogicalType::VARCHAR, fields_type}, LogicalType::VARCHAR,
	                        BibExec<marc::BibDialect::BIBLATEX, BIBLATEX_NAME>);
	MarcRegisterScalar(loader, biblatex);

	ScalarFunction bibtex(BIBTEX_NAME, {LogicalType::VARCHAR, fields_type}, LogicalType::VARCHAR,
	                      BibExec<marc::BibDialect::BIBTEX, BIBTEX_NAME>);
	MarcRegisterScalar(loader, bibtex);

	TableFunction read_bib("read_bib", {LogicalType::VARCHAR}, BibScan, BibBind, BibInitGlobal, BibInitLocal);
	MarcNameParameters(read_bib, {"path"});
	MarcAddReaderOption(read_bib, "ignore_errors", LogicalType::BOOLEAN);
	read_bib.projection_pushdown = true;
	MarcRegisterReader(loader, std::move(read_bib), "read_bib", "BibTeX");
}

} // namespace duckdb
