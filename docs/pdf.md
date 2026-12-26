# Importing PDF books

Select a local `.pdf` file up to 32 MiB. Omnira reads it offline and leaves the original untouched. Text PDFs use the regular reader and text-to-speech. Certain scanned books can open in the illustrated reader. These scan changes are unverified.

## What to expect

- The title and author come from the PDF information dictionary. Missing titles use the filename. A missing author stays blank. A valid Subject of up to 4,096 bytes supplies the synopsis for text and scanned books.
- Reading order follows the PDF page tree. Chapter labels refer to the original one-based page numbers. Blank pages and image-only pages contribute no text. Entirely empty page ranges stay out of the table of contents.
- Text follows the document’s stored text operations. Multi-column pages, unusual font mappings, complex scripts and positioned text can produce missing spaces, unreadable characters or incorrect line order. The text reader omits page layout, inline artwork, forms, links, attachments and annotations. A suitable JPEG on the first page can supply the cover.
- With no readable text, each page must draw one completely visible image up to 4 MiB. Supported pages use JPEG, 1-, 2-, 4- or 8-bit grayscale (DeviceGray), or 8-bit RGB. Grayscale and RGB samples can be uncompressed or use Flate. Flate supports identity (1), TIFF horizontal differencing (2) and PNG predictors (10–15). Predictor settings must match the image width, color channels and bit depth. Only PNG prediction uses a filter byte on every row. Both the inflated rows including filter bytes and the expanded 8-bit samples must fit in 4 MiB. Packed grayscale keeps its full resolution. Page rotation in quarter turns is supported. A single drawing can span up to 16 ordered command streams. Raw and decoded commands each have an 8 KiB total limit. Ambiguous joins are rejected. Decode supports the default `[0 1]` per component and inverted `[1 0]` for DeviceGray JPEG, raw and Flate scans. Any other Decode range, mask, annotation, overlay, clipped image or complex layout prevents import of the entire scan.
- Scans use the illustrated reader for offline zoom and paging. The same stored page limits apply as for CBZ. Search, selection and speech need a text layer.
- Mixed documents keep their previous text import. To preserve page images from a mixed or unsupported PDF, use a CBZ containing the rendered pages. To read the text aloud, import a searchable version. Encrypted documents need a separate unencrypted copy.
- A malformed page, failed text extraction or exceeded limit aborts the import. The library receives the book and all its chapters together only after parsing succeeds.

### Chapter boundaries

The chapter sizes follow the desktop implementation in IReader’s `domain/src/desktopMain/kotlin/ireader/domain/usecases/pdf/ImportPdf.kt`. Both Omnira platforms use the same Rust adapter. Scans can split into shorter groups to fit the illustrated chapter limits.

| Document length | Pages per chapter |
| --- | ---: |
| Up to 10 pages | Entire document |
| 11–50 pages | 5 |
| 51–100 pages | 10 |
| 101–500 pages | 20 |
| 501–2,048 pages | 50 |

## Implementation and limits

`engine/src/data/pdf.rs` uses [lopdf’s load options](https://docs.rs/lopdf/0.48.0/lopdf/struct.LoadOptions.html) and [bounded text extraction](https://docs.rs/lopdf/0.48.0/lopdf/struct.Document.html#method.extract_text_with_limit). The parser receives bytes only. It does not open links, launch external programs, run document actions or install fonts. The adapter runs on one dedicated worker thread at a time within the native engine. It needs no separate PDF binary.

The adapter accepts files up to 32 MiB and 2,048 pages. It applies a 4 MiB decompression limit when loading individual object and cross-reference streams and extracting page content and font mappings. It checks the parsed document for at most 100,000 objects and budgets 32 MiB for extracted text including page separators. It checks a 30-second deadline between pages and after extraction. A single parser call can run longer. These bounds do not impose a fixed process memory ceiling or provide OS-level isolation.

From `engine/` after dependency setup, run `cargo test --offline --locked --test pdf --jobs 2` on Windows. With the Android NDK configured, run `cargo ndk -t arm64-v8a --platform 24 check --offline --locked --jobs 2` for the Rust arm64 cross-check. Tests generate temporary synthetic PDFs, including compressed Unicode text, out-of-order page objects, protection, scans and malformed input.
