//! BibTeX/BibLaTeX mapping layer (see bibtex.hpp for the API and the mapping
//! summary).  Written from the same public specifications as the SQL macros
//! it ports - MARC 21 (Library of Congress), the BibLaTeX manual, the babel
//! language definitions and the LaTeX literature (Lamport; the comprehensive
//! LaTeX symbol list) - as an original implementation.  WriteBib is
//! byte-exact with marc_biblatex / marc_bibtex; ParseBib follows read_bib.
//
//! A single TeX mapping table (TEX_TABLE) drives both directions: each entry
//! pairs a Unicode code point with the command name and argument whose
//! braced form {\cmd arg} is the character's LaTeX encoding; the decode
//! direction looks the body (cmd + arg) up in the same table.  The language
//! table (LANG_TABLE) works the same way for ISO 639-2 <-> babel names.
#include "marc/bibtex.hpp"
#include "marc/idnorm.hpp"

#include <algorithm>
#include <cctype>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace marc {

namespace {

// ---------------------------------------------------------------------------
// Small string helpers matching the SQL macro semantics.
// ---------------------------------------------------------------------------

// SQL trim(): leading and trailing spaces (U+0020) only.
std::string_view TrimSpaces(std::string_view s) {
	while (!s.empty() && s.front() == ' ') {
		s.remove_prefix(1);
	}
	while (!s.empty() && s.back() == ' ') {
		s.remove_suffix(1);
	}
	return s;
}

std::string ToLower(std::string_view s) {
	std::string out(s);
	for (auto &c : out) {
		if (c >= 'A' && c <= 'Z') {
			c = static_cast<char>(c - 'A' + 'a');
		}
	}
	return out;
}

bool IsDigitChar(char c) {
	return c >= '0' && c <= '9';
}

// RE2 \s = [\t\n\f\r ] (no vertical tab).
bool IsRe2Space(char c) {
	return c == ' ' || c == '\t' || c == '\n' || c == '\f' || c == '\r';
}

// marc_bl_chomp: CR/LF -> space, strip trailing [\s/:;,]+, trim, empty->null.
// The `extra` parameter adds characters to the trailing strip set; chompd
// passes "." to also drop a trailing period.
std::optional<std::string> Chomp(std::string_view v, std::string_view extra = "") {
	std::string s(v);
	for (auto &c : s) {
		if (c == '\r' || c == '\n') {
			c = ' ';
		}
	}
	// Strip trailing [\s/:;,] plus any extra characters.
	while (!s.empty()) {
		char c = s.back();
		if (IsRe2Space(c) || c == '/' || c == ':' || c == ';' || c == ',' ||
		    extra.find(c) != std::string_view::npos) {
			s.pop_back();
		} else {
			break;
		}
	}
	std::string_view trimmed = TrimSpaces(s);
	if (trimmed.empty()) {
		return std::nullopt;
	}
	return std::string(trimmed);
}

std::optional<std::string> ChompD(std::string_view v) {
	return Chomp(v, ".");
}

// regexp_extract(v, '[0-9]{4}'): the first run of four digits, else null.
std::optional<std::string> ExtractFirstYear(std::string_view s) {
	for (size_t i = 0; i + 4 <= s.size(); i++) {
		if (IsDigitChar(s[i]) && IsDigitChar(s[i + 1]) && IsDigitChar(s[i + 2]) && IsDigitChar(s[i + 3])) {
			return std::string(s.substr(i, 4));
		}
	}
	return std::nullopt;
}

// regexp_extract(v, '^[0-9]{4}$'): the whole string is exactly four digits.
std::optional<std::string> ExtractFullYear(std::string_view s) {
	if (s.size() == 4 && IsDigitChar(s[0]) && IsDigitChar(s[1]) && IsDigitChar(s[2]) && IsDigitChar(s[3])) {
		return std::string(s);
	}
	return std::nullopt;
}

// ---------------------------------------------------------------------------
// Record navigation helpers (equivalents of the marc_* SQL macros).
// ---------------------------------------------------------------------------

// marc_control_field(fields, tag): the first field's control value, or "".
std::string ControlField(const Record &rec, const char *tag) {
	for (auto &f : rec.fields) {
		if (f.tag == tag) {
			return f.is_control ? f.control_value : "";
		}
	}
	return "";
}

// marc_control_pos(val, start, len): 0-based substring, "" when past the end.
std::string ControlPos(std::string_view val, size_t start, size_t len) {
	if (start >= val.size()) {
		return "";
	}
	return std::string(val.substr(start, std::min(len, val.size() - start)));
}

std::string ControlPosOf(const Record &rec, const char *tag, size_t start, size_t len) {
	return ControlPos(ControlField(rec, tag), start, len);
}

// marc_subfields(fields, tag, code): every matching subfield value in order.
std::vector<std::string> SubfieldValues(const Record &rec, const char *tag, const char *code) {
	std::vector<std::string> out;
	for (auto &f : rec.fields) {
		if (f.tag == tag && !f.is_control) {
			for (auto &sf : f.subfields) {
				if (sf.code == code) {
					out.push_back(sf.value);
				}
			}
		}
	}
	return out;
}

// marc_subfield(fields, tag, code): the first matching value, or "".
std::string SubfieldValue(const Record &rec, const char *tag, const char *code) {
	for (auto &f : rec.fields) {
		if (f.tag == tag && !f.is_control) {
			for (auto &sf : f.subfields) {
				if (sf.code == code) {
					return sf.value;
				}
			}
		}
	}
	return "";
}

// marc_bl_sf(f, code): the first subfield of one field, or "".
std::string FieldSubfield(const Field &f, const char *code) {
	for (auto &sf : f.subfields) {
		if (sf.code == code) {
			return sf.value;
		}
	}
	return "";
}

// Leader/06 (type of record) and Leader/07 (bibliographic level).
char RecordType(const Record &rec) {
	return rec.leader.size() > 6 ? rec.leader[6] : ' ';
}

char BibLevel(const Record &rec) {
	return rec.leader.size() > 7 ? rec.leader[7] : ' ';
}

// ---------------------------------------------------------------------------
// TeX mapping table: one entry per mapped character, used in both directions.
// Encode: U+XXXX -> "{" + "\\" + cmd + arg + "}".
// Decode: look up the body (cmd + arg) between "{"\\" and "}".
// ---------------------------------------------------------------------------

struct TexMapEntry {
	char32_t codepoint;
	const char *cmd;
	const char *arg;
};

// Written from the accent and special-character commands documented in the
// LaTeX literature; extend by adding rows.  Must stay in sync with the
// marc_bl_texchar / marc_rb_texgroup CASE tables in bibtex.sql / readbib.sql.
const TexMapEntry TEX_TABLE[] = {
    // Acute accent: {\'a} .. {\'Z}
    {U'á', "'", "a"},   {U'é', "'", "e"},   {U'í', "'", "i"},   {U'ó', "'", "o"},
    {U'ú', "'", "u"},   {U'ý', "'", "y"},   {U'ć', "'", "c"},   {U'ĺ', "'", "l"},
    {U'ń', "'", "n"},   {U'ŕ', "'", "r"},   {U'ś', "'", "s"},   {U'ź', "'", "z"},
    {U'Á', "'", "A"},   {U'É', "'", "E"},   {U'Í', "'", "I"},   {U'Ó', "'", "O"},
    {U'Ú', "'", "U"},   {U'Ý', "'", "Y"},   {U'Ć', "'", "C"},   {U'Ĺ', "'", "L"},
    {U'Ń', "'", "N"},   {U'Ŕ', "'", "R"},   {U'Ś', "'", "S"},   {U'Ź', "'", "Z"},
    // Grave accent: {\`a} .. {\`U}
    {U'à', "`", "a"},   {U'è', "`", "e"},   {U'ì', "`", "i"},   {U'ò', "`", "o"},
    {U'ù', "`", "u"},   {U'À', "`", "A"},   {U'È', "`", "E"},   {U'Ì', "`", "I"},
    {U'Ò', "`", "O"},   {U'Ù', "`", "U"},
    // Circumflex: {\^a} .. {\^U}
    {U'â', "^", "a"},   {U'ê', "^", "e"},   {U'î', "^", "i"},   {U'ô', "^", "o"},
    {U'û', "^", "u"},   {U'Â', "^", "A"},   {U'Ê', "^", "E"},   {U'Î', "^", "I"},
    {U'Ô', "^", "O"},   {U'Û', "^", "U"},
    // Tilde: {\~a} .. {\~O}
    {U'ã', "~", "a"},   {U'ñ', "~", "n"},   {U'õ', "~", "o"},
    {U'Ã', "~", "A"},   {U'Ñ', "~", "N"},   {U'Õ', "~", "O"},
    // Umlaut/dieresis: {\"a} .. {\"Y}
    {U'ä', "\"", "a"},  {U'ë', "\"", "e"},  {U'ï', "\"", "i"},  {U'ö', "\"", "o"},
    {U'ü', "\"", "u"},  {U'ÿ', "\"", "y"},
    {U'Ä', "\"", "A"},  {U'Ë', "\"", "E"},  {U'Ï', "\"", "I"},  {U'Ö', "\"", "O"},
    {U'Ü', "\"", "U"},  {U'Ÿ', "\"", "Y"},
    // Ring above: {\aa} {\AA} {\r{u}} {\r{U}}
    {U'å', "a", "a"},   {U'Å', "A", "A"},
    {U'ů', "r", "{u}"}, {U'Ů', "r", "{U}"},
    // Cedilla: {\c{c}} .. {\c{T}}
    {U'ç', "c", "{c}"}, {U'Ç', "c", "{C}"},
    {U'ş', "c", "{s}"}, {U'Ş', "c", "{S}"},
    {U'ţ', "c", "{t}"}, {U'Ţ', "c", "{T}"},
    // Caron: {\v{c}} .. {\v{Z}}
    {U'č', "v", "{c}"}, {U'ď', "v", "{d}"}, {U'ě', "v", "{e}"}, {U'ň', "v", "{n}"},
    {U'ř', "v", "{r}"}, {U'š', "v", "{s}"}, {U'ť', "v", "{t}"}, {U'ž', "v", "{z}"},
    {U'Č', "v", "{C}"}, {U'Ď', "v", "{D}"}, {U'Ě', "v", "{E}"}, {U'Ň', "v", "{N}"},
    {U'Ř', "v", "{R}"}, {U'Š', "v", "{S}"}, {U'Ť', "v", "{T}"}, {U'Ž', "v", "{Z}"},
    // Ogonek: {\k{a}} .. {\k{E}}
    {U'ą', "k", "{a}"}, {U'ę', "k", "{e}"},
    {U'Ą', "k", "{A}"}, {U'Ę', "k", "{E}"},
    // Macron: {\=a} .. {\=U}
    {U'ā', "=", "a"},   {U'ē', "=", "e"},   {U'ī', "=", "i"},   {U'ō', "=", "o"},
    {U'ū', "=", "u"},   {U'Ā', "=", "A"},   {U'Ē', "=", "E"},   {U'Ī', "=", "I"},
    {U'Ō', "=", "O"},   {U'Ū', "=", "U"},
    // Breve: {\u{a}} {\u{A}}
    {U'ă', "u", "{a}"}, {U'Ă', "u", "{A}"},
    // Double acute: {\H{o}} .. {\H{U}}
    {U'ő', "H", "{o}"}, {U'ű', "H", "{u}"},
    {U'Ő', "H", "{O}"}, {U'Ű', "H", "{U}"},
    // Dot above: {\.z} {\.Z}
    {U'ż', ".", "z"},   {U'Ż', ".", "Z"},
    // Special letters (no argument): {\o} {\O} {\l} {\L} {\ae} {\AE} {\oe} {\OE} {\ss}
    {U'ø', "o", ""},    {U'Ø', "O", ""},
    {U'ł', "l", ""},    {U'Ł', "L", ""},
    {U'æ', "ae", ""},   {U'Æ', "AE", ""},
    {U'œ', "oe", ""},   {U'Œ', "OE", ""},
    {U'ß', "ss", ""},
};

// marc_bl_texcmd(cmd, arg): '{' + '\\' + cmd + arg + '}'.
std::string TexCmd(std::string_view cmd, std::string_view arg) {
	std::string out = "{";
	out.push_back('\\');
	out += cmd;
	out += arg;
	out.push_back('}');
	return out;
}

// marc_bl_texchar(c): one character's LaTeX form, or the character itself.
void TexEncodeChar(char32_t cp, std::string &out) {
	for (const auto &entry : TEX_TABLE) {
		if (entry.codepoint == cp) {
			out += TexCmd(entry.cmd, entry.arg);
			return;
		}
	}
	out += Utf8Encode(std::u32string(1, cp));
}

// marc_bl_texescape(v): a whole value with every mapped character replaced.
std::string TexEscape(std::string_view v) {
	std::string out;
	out.reserve(v.size());
	for (char32_t cp : Utf8DecodeLossy(v)) {
		TexEncodeChar(cp, out);
	}
	return out;
}

// marc_rb_texgroup(g): one brace group's decoded character.  Groups of the
// form "{\<body>}" map back through the reverse of TEX_TABLE; anything else
// passes through unchanged.
std::string TexGroupDecode(std::string_view group) {
	// group includes the surrounding braces; body is between "{"\\" and "}".
	if (group.size() < 3 || group[0] != '{' || group[1] != '\\' || group.back() != '}') {
		return std::string(group);
	}
	std::string_view body = group.substr(2, group.size() - 3);
	for (const auto &entry : TEX_TABLE) {
		std::string key = std::string(entry.cmd) + entry.arg;
		if (body == key) {
			return Utf8Encode(std::u32string(1, entry.codepoint));
		}
	}
	return std::string(group);
}

// Find the end (index of the closing '}') of the brace group starting at
// `start`, matching the SQL regex \{[^{}]*\{[^{}]*\}[^{}]*\}|\{[^{}]*\}:
// a group with at most one level of nesting.  Returns npos when unbalanced.
size_t FindTexGroupEnd(std::string_view v, size_t start) {
	size_t i = start + 1;
	bool saw_nested = false;
	while (i < v.size()) {
		if (v[i] == '{') {
			if (saw_nested) {
				return std::string_view::npos; // deeper than the regex admits
			}
			saw_nested = true;
			// Skip the nested group.
			size_t nested_end = v.find('}', i + 1);
			if (nested_end == std::string_view::npos) {
				return std::string_view::npos;
			}
			i = nested_end + 1;
			continue;
		}
		if (v[i] == '}') {
			return i;
		}
		i++;
	}
	return std::string_view::npos;
}

// marc_rb_texdecode(v): every LaTeX escape group decoded back to Unicode.
std::string TexDecode(std::string_view v) {
	std::string out;
	out.reserve(v.size());
	size_t i = 0;
	while (i < v.size()) {
		if (v[i] == '{' && i + 1 < v.size() && v[i + 1] == '\\') {
			size_t end = FindTexGroupEnd(v, i);
			if (end != std::string_view::npos) {
				std::string_view group = v.substr(i, end - i + 1);
				std::string decoded = TexGroupDecode(group);
				if (decoded != std::string(group)) {
					out += decoded;
					i = end + 1;
					continue;
				}
			}
		}
		out.push_back(v[i]);
		i++;
	}
	return out;
}

// marc_rb_unprotect(v): one layer of protection braces removed when the
// value is entirely wrapped in a balanced outer pair.
std::string_view Unprotect(std::string_view v) {
	if (v.size() < 2 || v.front() != '{' || v.back() != '}') {
		return v;
	}
	int depth = 1;
	for (size_t i = 1; i < v.size() - 1; i++) {
		if (v[i] == '{') {
			depth++;
		} else if (v[i] == '}') {
			depth--;
			if (depth == 0) {
				return v; // outer pair closes early; not fully wrapped
			}
		}
	}
	if (depth == 1) {
		return v.substr(1, v.size() - 2);
	}
	return v;
}

// ---------------------------------------------------------------------------
// Language table: ISO 639-2 <-> babel language names, both directions.
// iso_b is the bibliographic code (produced on decode); iso_t is the
// terminological alias (also accepted on encode), nullptr when identical.
// ---------------------------------------------------------------------------

struct LangMapEntry {
	const char *babel;
	const char *iso_b;
	const char *iso_t;
};

const LangMapEntry LANG_TABLE[] = {
    {"english", "eng", nullptr},       {"french", "fre", "fra"},
    {"german", "ger", "deu"},          {"spanish", "spa", nullptr},
    {"italian", "ita", nullptr},       {"portuguese", "por", nullptr},
    {"russian", "rus", nullptr},       {"ukrainian", "ukr", nullptr},
    {"polish", "pol", nullptr},        {"czech", "cze", "ces"},
    {"slovak", "slo", "slk"},          {"hungarian", "hun", nullptr},
    {"romanian", "rum", "ron"},        {"bulgarian", "bul", nullptr},
    {"croatian", "hrv", nullptr},      {"serbian", "srp", nullptr},
    {"slovenian", "slv", nullptr},     {"latin", "lat", nullptr},
    {"greek", "gre", "ell"},           {"polutonikogreek", "grc", nullptr},
    {"hebrew", "heb", nullptr},        {"arabic", "ara", nullptr},
    {"farsi", "per", "fas"},           {"hindi", "hin", nullptr},
    {"bengali", "ben", nullptr},       {"tamil", "tam", nullptr},
    {"telugu", "tel", nullptr},        {"sanskrit", "san", nullptr},
    {"japanese", "jpn", nullptr},      {"chinese", "chi", "zho"},
    {"korean", "kor", nullptr},        {"vietnamese", "vie", nullptr},
    {"thai", "tha", nullptr},          {"indonesian", "ind", nullptr},
    {"malay", "may", "msa"},           {"dutch", "dut", "nld"},
    {"swedish", "swe", nullptr},       {"norsk", "nor", nullptr},
    {"danish", "dan", nullptr},        {"finnish", "fin", nullptr},
    {"icelandic", "ice", "isl"},       {"irish", "gle", nullptr},
    {"scottish", "gla", nullptr},      {"welsh", "wel", "cym"},
    {"catalan", "cat", nullptr},       {"galician", "glg", nullptr},
    {"basque", "baq", "eus"},          {"estonian", "est", nullptr},
    {"latvian", "lav", nullptr},       {"lithuanian", "lit", nullptr},
    {"turkish", "tur", nullptr},       {"esperanto", "epo", nullptr},
    {"albanian", "alb", "sqi"},        {"armenian", "arm", "hye"},
    {"georgian", "geo", "kat"},        {"azerbaijani", "aze", nullptr},
    {"kazakh", "kaz", nullptr},        {"uzbek", "uzb", nullptr},
    {"mongolian", "mon", nullptr},     {"nepali", "nep", nullptr},
    {"urdu", "urd", nullptr},          {"punjabi", "pan", nullptr},
    {"gujarati", "guj", nullptr},      {"kannada", "kan", nullptr},
    {"malayalam", "mal", nullptr},     {"marathi", "mar", nullptr},
    {"sinhala", "sin", nullptr},       {"amharic", "amh", nullptr},
    {"swahili", "swa", nullptr},       {"afrikaans", "afr", nullptr},
    {"haitian", "hat", nullptr},
};

// marc_bl_langid: 008/35-37 code -> babel name, "" when unmapped.
std::string LangIdFromCode(std::string_view code) {
	std::string lower = ToLower(code);
	for (const auto &entry : LANG_TABLE) {
		if (lower == entry.iso_b || (entry.iso_t && lower == entry.iso_t)) {
			return entry.babel;
		}
	}
	return "";
}

// marc_rb_langcode: babel name -> ISO 639-2 bibliographic code, "" when
// unmapped.
std::string LangCodeFromId(std::string_view langid) {
	std::string lower = ToLower(TrimSpaces(langid));
	for (const auto &entry : LANG_TABLE) {
		if (lower == entry.babel) {
			return entry.iso_b;
		}
	}
	return "";
}

// ---------------------------------------------------------------------------
// Entry type detection (marc_bl_entrytype / marc_btx_entrytype).
// ---------------------------------------------------------------------------

std::string BiblatexEntryType(const Record &rec) {
	char rt = RecordType(rec);
	char bl = BibLevel(rec);
	if (rt == 'a') {
		std::string nature = ControlPosOf(rec, "008", 24, 4);
		if (nature.find('m') != std::string::npos) {
			return "thesis";
		}
		if (nature.find('t') != std::string::npos) {
			return "report";
		}
		if (bl == 's') {
			return "periodical";
		}
		if (bl == 'b') {
			return "article";
		}
		if (bl == 'a') {
			return "inbook";
		}
		if (bl == 'i') {
			return "online";
		}
		return "book";
	}
	if (rt == 't') {
		return "book";
	}
	if (rt == 'c' || rt == 'd') {
		return "music";
	}
	if (rt == 'e' || rt == 'f') {
		return "book";
	}
	if (rt == 'g') {
		return "video";
	}
	if (rt == 'i' || rt == 'j') {
		return "audio";
	}
	if (rt == 'm') {
		std::string type_of_file = ControlPosOf(rec, "008", 26, 1);
		if (type_of_file == "a") {
			return "dataset";
		}
		if (type_of_file == "b") {
			return "software";
		}
		return "online";
	}
	return "misc";
}

std::string BibtexEntryType(const Record &rec) {
	std::string bl_type = BiblatexEntryType(rec);
	if (bl_type == "book") {
		return "book";
	}
	if (bl_type == "article") {
		return "article";
	}
	if (bl_type == "inbook") {
		return "inbook";
	}
	if (bl_type == "thesis") {
		std::string dissertation = ToLower(SubfieldValue(rec, "502", "a"));
		if (dissertation.find("master") != std::string::npos) {
			return "mastersthesis";
		}
		return "phdthesis";
	}
	if (bl_type == "report") {
		return "techreport";
	}
	return "misc";
}

// ---------------------------------------------------------------------------
// Citation key (marc_bl_key).
// ---------------------------------------------------------------------------

bool IsKeyChar(char c) {
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '.' ||
	       c == ':' || c == '/' || c == '+' || c == '-';
}

std::string CitationKey(const Record &rec) {
	std::string raw = ControlField(rec, "001");
	std::string_view trimmed = TrimSpaces(raw);
	std::string key;
	key.reserve(trimmed.size());
	for (char c : trimmed) {
		key.push_back(IsKeyChar(c) ? c : '_');
	}
	if (key.empty()) {
		return "record";
	}
	return key;
}

// ---------------------------------------------------------------------------
// Field extraction helpers shared by both dialects.
// ---------------------------------------------------------------------------

// marc_bl_role(f): 'editor' when the relator says so, 'author' otherwise.
bool IsEditorRole(const Field &f) {
	std::string relator_code = ToLower(TrimSpaces(FieldSubfield(f, "4")));
	if (relator_code == "edt") {
		return true;
	}
	std::string relator_term = ToLower(FieldSubfield(f, "e"));
	return relator_term.find("editor") != std::string::npos;
}

// marc_bl_name(f): the chomped $a, or null.
std::optional<std::string> FieldName(const Field &f) {
	return Chomp(FieldSubfield(f, "a"));
}

// marc_bl_names(fields, role): names of every 100/700 field with the role.
std::vector<std::string> CollectNames(const Record &rec, bool want_editor) {
	std::vector<std::string> out;
	for (auto &f : rec.fields) {
		if ((f.tag == "100" || f.tag == "700") && !f.is_control && IsEditorRole(f) == want_editor) {
			auto name = FieldName(f);
			if (name) {
				out.push_back(*name);
			}
		}
	}
	return out;
}

std::string JoinNames(const std::vector<std::string> &names) {
	std::string out;
	for (size_t i = 0; i < names.size(); i++) {
		if (i > 0) {
			out += " and ";
		}
		out += names[i];
	}
	return out;
}

// marc_bl_pubfield(fields): RDA 264 _1 preferred, then 260, then any 264.
const Field *ProvisionField(const Record &rec) {
	const Field *first_260 = nullptr;
	const Field *first_264 = nullptr;
	for (auto &f : rec.fields) {
		if (f.is_control) {
			continue;
		}
		if (f.tag == "264") {
			if (!first_264) {
				first_264 = &f;
			}
			if (f.ind2 == "1") {
				return &f;
			}
		} else if (f.tag == "260" && !first_260) {
			first_260 = &f;
		}
	}
	if (first_260) {
		return first_260;
	}
	return first_264;
}

// marc_bl_date(fields): first 4-digit year in the provision $c, else 008/07-10
// when four digits, else the $c value unbracketed and period-trimmed.
std::optional<std::string> PublicationDate(const Record &rec) {
	const Field *pub = ProvisionField(rec);
	std::string c_value = pub ? FieldSubfield(*pub, "c") : "";
	if (auto year = ExtractFirstYear(c_value)) {
		return year;
	}
	if (auto year = ExtractFullYear(ControlPosOf(rec, "008", 7, 4))) {
		return year;
	}
	// Unbracket and chomp-with-period.
	std::string unbracketed;
	unbracketed.reserve(c_value.size());
	for (char c : c_value) {
		if (c != '[' && c != ']') {
			unbracketed.push_back(c);
		}
	}
	return ChompD(unbracketed);
}

// marc_bl_values(fields, tag, code): chomped, non-empty values across fields.
std::vector<std::string> ChompedValues(const Record &rec, const char *tag, const char *code) {
	std::vector<std::string> out;
	for (auto &v : SubfieldValues(rec, tag, code)) {
		if (auto chomped = Chomp(v)) {
			out.push_back(*chomped);
		}
	}
	return out;
}

// isbn/issn values: chomped, normalized when possible, joined with '; '.
std::string JoinedIdentifiers(const Record &rec, const char *tag, bool is_isbn) {
	auto values = ChompedValues(rec, tag, "a");
	std::string out;
	for (size_t i = 0; i < values.size(); i++) {
		if (i > 0) {
			out += "; ";
		}
		std::string normalized = is_isbn ? NormalizeIsbn(values[i]) : NormalizeIssn(values[i]);
		out += normalized.empty() ? values[i] : normalized;
	}
	return out;
}

// ---------------------------------------------------------------------------
// Entry assembly (marc_biblatex / marc_bibtex).
// ---------------------------------------------------------------------------

// marc_bl_field(name, value): one '  name = {value},' line, or "" when the
// value is absent or empty.  For BIBTEX (tex_escape=true), marc_btx_field
// applies TexEscape first and marc_bl_field trims the escaped result, so the
// null check and the emitted value both use the escaped form.
std::string FieldLine(const char *name, const std::optional<std::string> &value, bool tex_escape) {
	if (!value) {
		return "";
	}
	std::string processed = tex_escape ? TexEscape(*value) : *value;
	std::string_view trimmed = TrimSpaces(processed);
	if (trimmed.empty()) {
		return "";
	}
	std::string out = "  ";
	out += name;
	out += " = {";
	out += trimmed;
	out += "},";
	return out;
}

std::string FieldLineRaw(const char *name, const std::string &value, bool tex_escape) {
	return FieldLine(name, std::optional<std::string>(value), tex_escape);
}

} // namespace

// ---------------------------------------------------------------------------
// WriteBib: one record as a .bib entry (marc_biblatex / marc_bibtex).
// ---------------------------------------------------------------------------

std::string WriteBib(const Record &record, BibDialect dialect) {
	bool is_bibtex = (dialect == BibDialect::BIBTEX);

	std::string entry_type = is_bibtex ? BibtexEntryType(record) : BiblatexEntryType(record);
	std::string key = CitationKey(record);

	// Field name pairs differ between dialects.
	const char *name_location = is_bibtex ? "address" : "location";
	const char *name_date = is_bibtex ? "year" : "date";
	const char *name_langid = is_bibtex ? "language" : "langid";

	std::vector<std::string> lines;

	// author / editor
	std::string authors = JoinNames(CollectNames(record, false));
	std::string editors = JoinNames(CollectNames(record, true));
	if (auto line = FieldLineRaw("author", authors, is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}
	if (auto line = FieldLineRaw("editor", editors, is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}

	// title / subtitle (bibtex combines under protection braces)
	if (is_bibtex) {
		// marc_btx_title: '{' + concat_ws(': ', chomp(245$a), chomp(245$b)) + '}'
		auto title_a = Chomp(SubfieldValue(record, "245", "a"));
		auto title_b = Chomp(SubfieldValue(record, "245", "b"));
		if (title_a || title_b) {
			std::string combined;
			if (title_a) {
				combined = *title_a;
			}
			if (title_b) {
				if (!combined.empty()) {
					combined += ": ";
				}
				combined += *title_b;
			}
			std::string protected_title = "{" + combined + "}";
			if (auto line = FieldLine("title", protected_title, true); !line.empty()) {
				lines.push_back(std::move(line));
			}
		}
	} else {
		if (auto line = FieldLine("title", Chomp(SubfieldValue(record, "245", "a")), false); !line.empty()) {
			lines.push_back(std::move(line));
		}
		if (auto line = FieldLine("subtitle", Chomp(SubfieldValue(record, "245", "b")), false); !line.empty()) {
			lines.push_back(std::move(line));
		}
	}

	// edition
	if (auto line = FieldLine("edition", Chomp(SubfieldValue(record, "250", "a")), is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}

	// location / publisher from the provision field
	const Field *pub = ProvisionField(record);
	std::optional<std::string> loc_val =
	    pub ? Chomp(FieldSubfield(*pub, "a")) : std::optional<std::string>();
	std::optional<std::string> pub_val =
	    pub ? Chomp(FieldSubfield(*pub, "b")) : std::optional<std::string>();
	if (auto line = FieldLine(name_location, loc_val, is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}
	if (auto line = FieldLine("publisher", pub_val, is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}

	// date / year
	if (auto line = FieldLine(name_date, PublicationDate(record), is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}

	// series / number
	if (auto line = FieldLine("series", Chomp(SubfieldValue(record, "490", "a")), is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}
	if (auto line = FieldLine("number", Chomp(SubfieldValue(record, "490", "v")), is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}

	// isbn / issn
	if (auto line = FieldLineRaw("isbn", JoinedIdentifiers(record, "020", true), is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}
	if (auto line = FieldLineRaw("issn", JoinedIdentifiers(record, "022", false), is_bibtex); !line.empty()) {
		lines.push_back(std::move(line));
	}

	// url (first 856 $u; marc_bl_field trims it, no chomp)
	{
		std::string url = SubfieldValue(record, "856", "u");
		if (auto line = FieldLineRaw("url", url, is_bibtex); !line.empty()) {
			lines.push_back(std::move(line));
		}
	}

	// langid / language
	{
		std::string langid = LangIdFromCode(ControlPosOf(record, "008", 35, 3));
		if (!langid.empty()) {
			if (auto line = FieldLineRaw(name_langid, langid, is_bibtex); !line.empty()) {
				lines.push_back(std::move(line));
			}
		}
	}

	// keywords
	{
		auto kw_values = ChompedValues(record, "650", "a");
		std::string keywords;
		for (size_t i = 0; i < kw_values.size(); i++) {
			if (i > 0) {
				keywords += ", ";
			}
			keywords += kw_values[i];
		}
		if (auto line = FieldLineRaw("keywords", keywords, is_bibtex); !line.empty()) {
			lines.push_back(std::move(line));
		}
	}

	// Assemble: '@' type '{' key ',' \n <lines joined \n> \n '}'
	std::string out = "@";
	out += entry_type;
	out += "{";
	out += key;
	out += ",\n";
	for (size_t i = 0; i < lines.size(); i++) {
		if (i > 0) {
			out += "\n";
		}
		out += lines[i];
	}
	out += "\n}";
	return out;
}

// ---------------------------------------------------------------------------
// ParseBib: .bib text as records (readbib.sql's read_bib).
// ---------------------------------------------------------------------------

namespace {

// Reverse entry-type mapping (marc_rb_typelevel): two characters, type of
// record then bibliographic level.
std::string TypeLevelForBibtype(std::string_view bibtype) {
	std::string t = ToLower(TrimSpaces(bibtype));
	if (t == "book") {
		return "am";
	}
	if (t == "inbook" || t == "incollection" || t == "inproceedings") {
		return "aa";
	}
	if (t == "article") {
		return "ab";
	}
	if (t == "periodical") {
		return "as";
	}
	if (t == "proceedings") {
		return "am";
	}
	if (t == "thesis" || t == "phdthesis" || t == "mastersthesis") {
		return "am";
	}
	if (t == "report" || t == "techreport") {
		return "am";
	}
	if (t == "online") {
		return "ai";
	}
	if (t == "dataset" || t == "software") {
		return "mm";
	}
	if (t == "music") {
		return "cm";
	}
	if (t == "video") {
		return "gm";
	}
	if (t == "audio") {
		return "im";
	}
	return "om";
}

// marc_rb_leader(bibtype): 24 characters; record length and base address are
// recomputed by the writer.
std::string LeaderForBibtype(std::string_view bibtype) {
	return "00000n" + TypeLevelForBibtype(bibtype) + " a22" + "00000" + "   " + "4500";
}

// Left-pad with spaces to width (SQL lpad(v, n, ' ')).
std::string PadLeft(std::string_view v, size_t width) {
	if (v.size() >= width) {
		return std::string(v);
	}
	return std::string(width - v.size(), ' ') + std::string(v);
}

// marc_rb_008(bibtype, year, lang): the 40-character 008.  Computer-file
// entries (dataset, software) get the computer-file layout with 008/26.
std::string Build008(std::string_view bibtype, const std::optional<std::string> &year,
                     const std::string &lang) {
	std::string t = ToLower(TrimSpaces(bibtype));
	bool is_computer_file = (t == "dataset" || t == "software");
	std::string date_type = year ? "s" : "n";
	std::string year_padded = PadLeft(year.value_or(""), 4);
	std::string lang_padded = PadLeft(lang, 3);

	if (is_computer_file) {
		char type_of_file = (t == "dataset") ? 'a' : 'b';
		std::string out = "000000";
		out += date_type;          // 06
		out += year_padded;        // 07-10
		out += "    ";             // 11-14
		out += "   ";              // 15-17
		out += "        ";         // 18-25
		out.push_back(type_of_file); // 26
		out += "        ";         // 27-34
		out += lang_padded;        // 35-37
		out += "  ";               // 38-39
		return out;
	}

	// Nature of contents at 24-27.
	std::string nature;
	if (t == "thesis" || t == "phdthesis" || t == "mastersthesis") {
		nature = "m";
	} else if (t == "report" || t == "techreport") {
		nature = "t";
	}
	std::string out = "000000";
	out += date_type;           // 06
	out += year_padded;         // 07-10
	out += "    ";              // 11-14
	out += "   ";               // 15-17
	out += "    ";              // 18-21
	out += " ";                 // 22
	out += " ";                 // 23
	out += PadLeft(nature, 4);  // 24-27
	out += " ";                 // 28
	out += " ";                 // 29
	out += " ";                 // 30
	out += " ";                 // 31
	out += " ";                 // 32
	out += " ";                 // 33
	out += " ";                 // 34
	out += lang_padded;         // 35-37
	out += " ";                 // 38
	out += " ";                 // 39
	return out;
}

// marc_rb_bibvalue(rest): one field value from the text after '='.
std::string ParseBibValue(std::string_view rest) {
	if (rest.empty()) {
		return "";
	}
	if (rest.front() == '{') {
		// Greedy to the last '}' (nested braces survive).
		size_t last = rest.rfind('}');
		if (last != std::string_view::npos && last > 0) {
			return std::string(rest.substr(1, last - 1));
		}
		return std::string(rest.substr(1));
	}
	if (rest.front() == '"') {
		size_t last = rest.rfind('"');
		if (last != std::string_view::npos && last > 0) {
			return std::string(rest.substr(1, last - 1));
		}
		return std::string(rest.substr(1));
	}
	// Bare value with ' # ' concatenation between parts.
	std::string out;
	size_t pos = 0;
	while (pos <= rest.size()) {
		size_t next = rest.find(" # ", pos);
		std::string_view part =
		    rest.substr(pos, next == std::string_view::npos ? std::string_view::npos : next - pos);
		std::string_view trimmed = TrimSpaces(part);
		if (!trimmed.empty()) {
			if (trimmed.front() == '{') {
				size_t last = trimmed.rfind('}');
				if (last != std::string_view::npos && last > 0) {
					out += trimmed.substr(1, last - 1);
				} else {
					out += trimmed.substr(1);
				}
			} else if (trimmed.front() == '"') {
				size_t last = trimmed.rfind('"');
				if (last != std::string_view::npos && last > 0) {
					out += trimmed.substr(1, last - 1);
				} else {
					out += trimmed.substr(1);
				}
			} else {
				// Bare: up to the first ','.
				size_t comma = trimmed.find(',');
				std::string_view bare = trimmed.substr(0, comma);
				out += TrimSpaces(bare);
			}
		}
		if (next == std::string_view::npos) {
			break;
		}
		pos = next + 3;
	}
	return out;
}

// Split on a literal separator (regexp_split_to_array with a plain string).
std::vector<std::string> SplitOn(std::string_view s, std::string_view sep) {
	std::vector<std::string> out;
	size_t pos = 0;
	while (pos <= s.size()) {
		size_t next = s.find(sep, pos);
		if (next == std::string_view::npos) {
			out.emplace_back(s.substr(pos));
			break;
		}
		out.emplace_back(s.substr(pos, next - pos));
		pos = next + sep.size();
	}
	return out;
}

// Add a data field, dropping empty subfield values (marc_rb_sflist); the
// field itself is skipped when no subfield survives.
void AddDataField(Record &rec, const char *tag, const char *ind1, const char *ind2,
                  std::vector<std::pair<const char *, std::string>> subfields) {
	Field f;
	f.tag = tag;
	f.is_control = false;
	f.ind1 = ind1;
	f.ind2 = ind2;
	for (auto &pair : subfields) {
		std::string_view trimmed = TrimSpaces(pair.second);
		if (!trimmed.empty()) {
			f.subfields.push_back(Subfield{std::string(pair.first), std::string(trimmed)});
		}
	}
	if (!f.subfields.empty()) {
		rec.fields.push_back(std::move(f));
	}
}

void AddControlField(Record &rec, const char *tag, std::string value) {
	Field f;
	f.tag = tag;
	f.is_control = true;
	f.control_value = std::move(value);
	rec.fields.push_back(std::move(f));
}

// One parsed entry's raw fields before MARC mapping.
struct BibEntry {
	std::string bib_type;
	std::string bib_key;
	std::string author, editor, title, subtitle, edition;
	std::string location, publisher, date_val;
	std::string series, number, isbn, issn, url, langid, keywords;
};

// Map one parsed entry to a MARC record (the read_bib marc_fields CTE).
// Fields are emitted in (tag, seq) order matching the SQL UNION ALL:
// 001, 008, 020, 022, 100, 245, 250, 264, 490, 650, 700, 856.
Record EntryToRecord(const BibEntry &entry) {
	Record rec;
	rec.leader = LeaderForBibtype(entry.bib_type);

	auto year = ExtractFirstYear(entry.date_val);
	std::string langcode = LangCodeFromId(entry.langid);

	AddControlField(rec, "001", entry.bib_key);
	AddControlField(rec, "008", Build008(entry.bib_type, year, langcode));

	// 020: one field per '; '-separated isbn value
	if (!entry.isbn.empty()) {
		for (auto &val : SplitOn(entry.isbn, "; ")) {
			AddDataField(rec, "020", " ", " ", {{"a", val}});
		}
	}
	// 022: one field per '; '-separated issn value
	if (!entry.issn.empty()) {
		for (auto &val : SplitOn(entry.issn, "; ")) {
			AddDataField(rec, "022", " ", " ", {{"a", val}});
		}
	}
	// 100: first author name; remaining author names go to 700 below
	std::vector<std::string> author_names;
	if (!entry.author.empty()) {
		author_names = SplitOn(entry.author, " and ");
		if (!author_names.empty()) {
			AddDataField(rec, "100", "1", " ", {{"a", author_names[0]}});
		}
	}
	// 245: title / subtitle
	if (!entry.title.empty() || !entry.subtitle.empty()) {
		AddDataField(rec, "245", "1", "0", {{"a", entry.title}, {"b", entry.subtitle}});
	}
	// 250: edition
	if (!entry.edition.empty()) {
		AddDataField(rec, "250", " ", " ", {{"a", entry.edition}});
	}
	// 264 _1: location / publisher / date
	if (!entry.location.empty() || !entry.publisher.empty() || !entry.date_val.empty()) {
		AddDataField(rec, "264", " ", "1",
		             {{"a", entry.location}, {"b", entry.publisher}, {"c", entry.date_val}});
	}
	// 490: series / number
	if (!entry.series.empty() || !entry.number.empty()) {
		AddDataField(rec, "490", " ", " ", {{"a", entry.series}, {"v", entry.number}});
	}
	// 650: one $a per ', '-separated keyword
	if (!entry.keywords.empty()) {
		Field f;
		f.tag = "650";
		f.is_control = false;
		f.ind1 = " ";
		f.ind2 = " ";
		for (auto &kw : SplitOn(entry.keywords, ", ")) {
			std::string_view trimmed = TrimSpaces(kw);
			if (!trimmed.empty()) {
				f.subfields.push_back(Subfield{"a", std::string(trimmed)});
			}
		}
		if (!f.subfields.empty()) {
			rec.fields.push_back(std::move(f));
		}
	}
	// 700: remaining author names (seq 10+ord), then editors with $4 edt
	// (seq 20+ord); both land on tag 700 so authors precede editors.
	for (size_t i = 1; i < author_names.size(); i++) {
		AddDataField(rec, "700", "1", " ", {{"a", author_names[i]}});
	}
	if (!entry.editor.empty()) {
		for (auto &name : SplitOn(entry.editor, " and ")) {
			AddDataField(rec, "700", "1", " ", {{"a", name}, {"4", "edt"}});
		}
	}
	// 856: url
	if (!entry.url.empty()) {
		AddDataField(rec, "856", "4", " ", {{"u", entry.url}});
	}
	return rec;
}

bool IsSkippedType(const std::string &lower_type) {
	return lower_type == "comment" || lower_type == "preamble" || lower_type == "string";
}

} // namespace

std::vector<Record> ParseBib(std::string_view text) {
	std::vector<Record> records;
	BibEntry current;
	bool in_entry = false;

	auto flush = [&]() {
		if (in_entry) {
			records.push_back(EntryToRecord(current));
			current = BibEntry();
			in_entry = false;
		}
	};

	size_t pos = 0;
	while (pos <= text.size()) {
		size_t eol = text.find('\n', pos);
		std::string_view line =
		    text.substr(pos, eol == std::string_view::npos ? std::string_view::npos : eol - pos);
		pos = eol == std::string_view::npos ? text.size() + 1 : eol + 1;

		// Strip trailing CR (the SQL replaces chr(13) with '' before splitting).
		if (!line.empty() && line.back() == '\r') {
			line.remove_suffix(1);
		}

		// Entry header: @type{key, or @type(key,
		if (!line.empty() && line[0] == '@') {
			size_t p = 1;
			while (p < line.size() &&
			       ((line[p] >= 'A' && line[p] <= 'Z') || (line[p] >= 'a' && line[p] <= 'z'))) {
				p++;
			}
			if (p == 1) {
				continue; // no type name; not a header
			}
			std::string bib_type = ToLower(line.substr(1, p - 1));
			while (p < line.size() && (line[p] == ' ' || line[p] == '\t')) {
				p++;
			}
			if (p >= line.size() || (line[p] != '{' && line[p] != '(')) {
				continue; // not a header line
			}
			p++; // past '{' or '('
			while (p < line.size() && (line[p] == ' ' || line[p] == '\t')) {
				p++;
			}
			// Key: up to the first ','
			size_t comma = line.find(',', p);
			std::string_view key =
			    line.substr(p, comma == std::string_view::npos ? std::string_view::npos : comma - p);
			flush();
			if (IsSkippedType(bib_type)) {
				continue;
			}
			current.bib_type = bib_type;
			current.bib_key = std::string(TrimSpaces(key));
			in_entry = true;
			continue;
		}

		if (!in_entry) {
			continue;
		}

		// Field line: \s*name\s*=\s*value
		std::string_view stripped = line;
		while (!stripped.empty() && (stripped.front() == ' ' || stripped.front() == '\t')) {
			stripped.remove_prefix(1);
		}
		if (stripped.empty()) {
			continue;
		}
		size_t name_end = 0;
		while (name_end < stripped.size() &&
		       ((stripped[name_end] >= 'A' && stripped[name_end] <= 'Z') ||
		        (stripped[name_end] >= 'a' && stripped[name_end] <= 'z'))) {
			name_end++;
		}
		if (name_end == 0) {
			continue;
		}
		std::string field_name = ToLower(stripped.substr(0, name_end));
		size_t p = name_end;
		while (p < stripped.size() && (stripped[p] == ' ' || stripped[p] == '\t')) {
			p++;
		}
		if (p >= stripped.size() || stripped[p] != '=') {
			continue;
		}
		p++;
		while (p < stripped.size() && (stripped[p] == ' ' || stripped[p] == '\t')) {
			p++;
		}
		std::string_view raw_value = stripped.substr(p);

		// marc_rb_texdecode(marc_rb_unprotect(marc_rb_bibvalue(...)))
		std::string value = ParseBibValue(raw_value);
		value = std::string(Unprotect(value));
		value = TexDecode(value);

		// Assign to the matching slot; both dialects' names accepted.
		if (field_name == "author") {
			current.author = value;
		} else if (field_name == "editor") {
			current.editor = value;
		} else if (field_name == "title") {
			current.title = value;
		} else if (field_name == "subtitle") {
			current.subtitle = value;
		} else if (field_name == "edition") {
			current.edition = value;
		} else if (field_name == "location" || field_name == "address") {
			current.location = value;
		} else if (field_name == "publisher") {
			current.publisher = value;
		} else if (field_name == "date" || field_name == "year") {
			current.date_val = value;
		} else if (field_name == "series") {
			current.series = value;
		} else if (field_name == "number") {
			current.number = value;
		} else if (field_name == "isbn") {
			current.isbn = value;
		} else if (field_name == "issn") {
			current.issn = value;
		} else if (field_name == "url") {
			current.url = value;
		} else if (field_name == "langid" || field_name == "language") {
			current.langid = value;
		} else if (field_name == "keywords") {
			current.keywords = value;
		}
		// Fields with no MARC mapping (journal, month, note, ...) are dropped.
	}
	flush();
	return records;
}

} // namespace marc
