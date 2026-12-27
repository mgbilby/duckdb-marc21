#pragma once

#include "duckdb.hpp"

#include "marc/compat.hpp"

namespace marc {
struct Record;
}

namespace duckdb {

class ExtensionLoader;

//! The readers the COPY formats are read back through.  COPY ... FROM is
//! bound by the multi-file framework around the matching reader, and the
//! readers are built in marc_extension.cpp, so they are handed over rather
//! than rebuilt here.  Empty on v1.5.x, which has no such binding.
struct MarcCopyReaders {
	TableFunction marc;
	TableFunction marcxml;
	TableFunction mrk;
	TableFunction marcjson;
	//! Batch-at-a-time callbacks for the binary MARC reader, which COPY ... FROM
	//! reads ISO 2709 through.  Empty on v1.5.x.
	MarcBatchCallbacks batch;
};

void RegisterMarcCopy(ExtensionLoader &loader, MarcCopyReaders readers);
void RegisterMarcScalars(ExtensionLoader &loader);
//! The STRUCT type of one element of the nested `fields` column.
const LogicalType &MarcFieldStructType();
//! A record's fields as the nested LIST(STRUCT) value (no tag filtering).
Value MarcFieldsToValue(const marc::Record &rec);
//! The inverse: a (leader, fields) value pair as a core Record.
marc::Record MarcValuesToRecord(const Value &leader, const Value &fields);
Value MarcStringsToList(const std::vector<std::string> &strings);
void RegisterMarcEditScalars(ExtensionLoader &loader);
void RegisterMarcClusterScalars(ExtensionLoader &loader);
void RegisterMarcAuthlinkScalars(ExtensionLoader &loader);
void RegisterMarcZ3950(ExtensionLoader &loader);
//! Table function marc_xslt_functions() plus the marc_xslt_stylesheet /
//! marc_xslt_library scalars over the embedded crosswalk registry.
void RegisterMarcXslt(ExtensionLoader &loader);
//! Scalars marc_biblatex(leader, fields) / marc_bibtex(leader, fields) â one
//! record as BibLaTeX / BibTeX text â and the read_bib(path) table function,
//! over the BibTeX core in src/core/bibtex.cpp (marc/bibtex.hpp).
void RegisterMarcBib(ExtensionLoader &loader);

class Marc21Extension : public Extension {
public:
	void Load(ExtensionLoader &loader) override;
	std::string Name() override;
	std::string Version() const override;
};

} // namespace duckdb

