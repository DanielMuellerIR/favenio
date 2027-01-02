#ifndef FAVENIO_HITS_H
#define FAVENIO_HITS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t *data;
    size_t count;
} FavenioHitsBuffer;

typedef struct {
    const uint8_t *data;
    size_t count;
} FavenioHitSlice;

typedef struct {
    size_t offset;
    size_t count;
} FavenioHitSpan;

typedef struct {
    FavenioHitSpan display;
    FavenioHitSpan encoded;
    bool has_encoded;
} FavenioHitGroupMember;

typedef struct {
    FavenioHitSpan filesystem_path;
    FavenioHitSpan filesystem_bytes;
    size_t member_start;
    size_t member_count;
    bool has_filesystem_bytes;
    bool is_directory;
    bool has_search_root;
} FavenioHitGroupInput;

typedef struct {
    FavenioHitSlice primary;
    FavenioHitSlice path;
    FavenioHitSlice kind;
    int64_t line;
    int64_t number;
    double seconds;
} FavenioHitSortFields;

/* Der Aufrufer gibt zurückgegebene Puffer über diese Funktion frei. */
void favenio_hits_buffer_free(FavenioHitsBuffer buffer);

/* 0 = ignoriert, 1 = Treffer-JSON, 2 = Fortschrittstext, 3 = Berichts-JSON,
   4 = ungültiger Bericht, 5 = Datumsbeleg-JSON, 6 = ungültiger Datumsbeleg. */
uint8_t favenio_hit_decode(const uint8_t *record, size_t count, FavenioHitsBuffer *output);

/* 1 = Ordner, 2 = Endung, 3 = Quellarchiv. Die JSON-Gruppen enthalten
   Schlüssel, Titel und die Indizes der Treffer. Alle Spannen beziehen
   sich auf bytes, die Archivbereiche auf members. */
FavenioHitsBuffer favenio_hits_groups(FavenioHitSlice bytes,
                                      const FavenioHitGroupInput *hits, size_t hit_count,
                                      const FavenioHitGroupMember *members, size_t member_count,
                                      FavenioHitSlice root, uint8_t mode);

/* 0 = Pfade mit Zeilenumbruch, 1 = Pfade mit NUL, 2 = JSONL, 3 = CSV. */
bool favenio_hits_export(FavenioHitSlice records, uint8_t format, FavenioHitsBuffer *output);
/* CSV-Teil mit dem für die gesamte Datei gewählten Spaltensatz. */
bool favenio_hits_export_csv_batch(FavenioHitSlice records, bool portable, bool header,
                                   FavenioHitsBuffer *output);
FavenioHitsBuffer favenio_hit_csv_field(FavenioHitSlice text);

/* 0 = Text, 1 = Ganzzahl, 2 = Unix-Sekunden. Für fehlende Zeilen und Ganzzahlen
   -1 übergeben, für fehlende Sekunden negative Unendlichkeit. */
int32_t favenio_hit_compare(FavenioHitSortFields left, FavenioHitSortFields right,
                            uint8_t primary_kind, bool ascending);

#endif
