//! Human messages. Commands, identifiers, codes and JSON keys are invariant.

pub(crate) fn failure(code: &str, es: bool) -> (&'static str, &'static str) {
    let (english, spanish) = match code {
        "invalid_input" => (
            (
                "Invalid arguments.",
                "Use --help on the command to check values and required options.",
            ),
            (
                "Argumentos no válidos.",
                "Consulta las opciones del comando con --help.",
            ),
        ),
        "limit" => (
            (
                "The requested workload exceeds a limit.",
                "Reduce the page, file or fixture size and retry.",
            ),
            (
                "La solicitud supera el límite.",
                "Reduce el tamaño de la página, archivo o colección.",
            ),
        ),
        "not_found" => (
            (
                "The requested item was not found.",
                "Check the selected profile, file and identifier.",
            ),
            (
                "No se encontró el elemento.",
                "Comprueba el perfil, el archivo y el identificador.",
            ),
        ),
        "busy" => (
            (
                "The selected resource is busy.",
                "Wait for the owner to finish or use --mode auto with the running server.",
            ),
            (
                "El recurso está ocupado.",
                "Espera a que termine el proceso o usa --mode auto.",
            ),
        ),
        "conflict" => (
            (
                "The operation conflicts with existing data.",
                "Reload the current state or choose a new destination.",
            ),
            (
                "Existe un conflicto con los datos actuales.",
                "Actualiza los datos o elige otro destino.",
            ),
        ),
        "damaged" => (
            (
                "The database or file failed validation.",
                "Keep the original. Run recovery inspect and review an independent backup.",
            ),
            (
                "La base de datos o el archivo no superó la validación.",
                "Conserva el original. Ejecuta recovery inspect y revisa una copia de seguridad.",
            ),
        ),
        "storage" => (
            (
                "The storage operation failed.",
                "Check permissions, available space and the selected file.",
            ),
            (
                "Falló la operación de almacenamiento.",
                "Comprueba permisos, espacio disponible y archivo.",
            ),
        ),
        "permission" => (
            (
                "Access was denied.",
                "Check the profile owner, app lock and source permissions in NextReader.",
            ),
            (
                "Acceso denegado.",
                "Comprueba el propietario, el bloqueo y los permisos de la fuente.",
            ),
        ),
        "verification_required" => (
            (
                "The source requires interactive verification.",
                "Open NextReader, complete verification and retry.",
            ),
            (
                "La fuente requiere verificación interactiva.",
                "Abre NextReader, completa la verificación y vuelve a intentarlo.",
            ),
        ),
        "confirmation_required" => (
            (
                "Confirmation is required.",
                "Review --dry-run before repeating the operation with --yes.",
            ),
            (
                "Se requiere confirmación.",
                "Revisa --dry-run antes de repetir la operación con --yes.",
            ),
        ),
        "consent_required" => (
            (
                "This operation would send private data.",
                "Review the provider and add --consent only if you approve the transfer.",
            ),
            (
                "Esta operación enviaría datos privados.",
                "Comprueba el proveedor y usa --consent solo si autorizas el envío.",
            ),
        ),
        "unavailable" => (
            (
                "This capability is unavailable in the selected mode.",
                "Check the platform, local server or provider setup with doctor.",
            ),
            (
                "La función no está disponible en este modo.",
                "Comprueba la plataforma, el servidor o el proveedor con doctor.",
            ),
        ),
        "incompatible" => (
            (
                "Versions or measurement conditions differ.",
                "Use matching builds, schemas and fixture settings.",
            ),
            (
                "Las versiones o condiciones son diferentes.",
                "Usa versiones, esquemas y datos de prueba compatibles.",
            ),
        ),
        "regression" => (
            (
                "The benchmark exceeded its threshold.",
                "Review the reported changes and repeat under comparable load.",
            ),
            (
                "La prueba de rendimiento superó el umbral.",
                "Revisa los cambios y repite la prueba con una carga comparable.",
            ),
        ),
        "contract" => (
            (
                "The response did not match the contract.",
                "Check client and server versions and rerun dev contracts verify.",
            ),
            (
                "La respuesta no cumple el contrato.",
                "Comprueba las versiones y ejecuta dev contracts verify.",
            ),
        ),
        "timeout" => (
            (
                "The time limit expired.",
                "Check any stored progress before retrying with a longer --timeout.",
            ),
            (
                "Se agotó el tiempo de espera.",
                "Comprueba el progreso guardado y aumenta --timeout.",
            ),
        ),
        "interrupted" => (
            (
                "Operation interrupted.",
                "Inspect saved progress before resuming.",
            ),
            (
                "Operación interrumpida.",
                "Revisa el progreso guardado antes de continuar.",
            ),
        ),
        _ => (
            (
                "The engine could not complete the operation.",
                "Run diagnostics and check the selected profile and permissions.",
            ),
            (
                "El motor no pudo completar la operación.",
                "Ejecuta diagnostics y comprueba el perfil y los permisos.",
            ),
        ),
    };
    if es { spanish } else { english }
}

pub(crate) fn label(key: &str, es: bool) -> String {
    let localized = match key {
        "database" => ("Database", "Base de datos"),
        "status" => ("Status", "Estado"),
        "schemaVersion" => ("Schema", "Esquema"),
        "targetSchema" => ("Supported schema", "Esquema compatible"),
        "developmentProfile" => ("Developer profile", "Perfil de desarrollo"),
        "offline" => ("Offline", "Sin conexión"),
        "runtime" => ("Runtime", "Entorno de ejecución"),
        "profile" => ("Profile", "Perfil"),
        "availableThreads" => ("Available threads", "Hilos disponibles"),
        "binaryBytes" => ("Binary bytes", "Bytes del ejecutable"),
        "linkedBooks" => ("Linked books", "Libros vinculados"),
        "snapshot" => ("Snapshot", "Instantánea"),
        "snapshots" => ("Snapshots", "Instantáneas"),
        "engineSchema" => ("Engine schema", "Esquema del motor"),
        "verified" => ("Verified", "Verificado"),
        "removed" => ("Removed", "Eliminado"),
        "downloadedChapters" => ("Downloaded chapters", "Capítulos descargados"),
        "unreadChapters" => ("Unread chapters", "Capítulos sin leer"),
        "operationId" => ("Operation ID", "ID de operación"),
        "level" => ("Recording level", "Nivel de registro"),
        "previous" => ("Previous level", "Nivel anterior"),
        "clearsRecording" => ("Clears recording", "Borra el registro"),
        "retainedEventsBefore" => ("Previous events", "Eventos anteriores"),
        "storageAndQueues" => ("Storage and queues", "Almacenamiento y colas"),
        "runtimeError" => (
            "Storage check error",
            "Error al comprobar el almacenamiento",
        ),
        "cliProcess" => ("Terminal process", "Proceso del terminal"),
        "cpuUs" => ("CPU time (µs)", "Tiempo de CPU (µs)"),
        "residentBytes" => ("Resident memory (bytes)", "Memoria residente (bytes)"),
        "peakBytes" => ("Peak memory (bytes)", "Memoria máxima (bytes)"),
        "databaseBytes" => ("Database (bytes)", "Base de datos (bytes)"),
        "walBytes" => ("Write-ahead log (bytes)", "Registro WAL (bytes)"),
        "pausedDownloads" => ("Paused downloads", "Descargas en pausa"),
        "failedDownloads" => ("Failed downloads", "Descargas fallidas"),
        "queuedChapters" => ("Chapters in queue", "Capítulos en cola"),
        "pausedChapters" => ("Chapters paused", "Capítulos en pausa"),
        "failedChapters" => ("Failed chapters", "Capítulos con errores"),
        "queuedTranslations" => ("Translations queued", "Traducciones en cola"),
        "runningTranslations" => ("Marked running", "Marcadas en curso"),
        "completedTranslations" => ("Completed translations", "Traducciones completadas"),
        "failedTranslations" => ("Failed translations", "Traducciones fallidas"),
        "cancelledTranslations" => ("Cancelled translations", "Traducciones canceladas"),
        "translationsPaused" => ("Translation queue paused", "Cola de traducción en pausa"),
        "sourceCacheFiles" => ("Source cache files", "Archivos de caché de fuentes"),
        "sourceCacheBytes" => ("Source cache (bytes)", "Caché de fuentes (bytes)"),
        "sourceCacheTruncated" => ("Partial cache count", "Recuento parcial de caché"),
        "performance" => ("Performance", "Rendimiento"),
        "eventCount" => ("Event count", "Número de eventos"),
        "slowDatabaseUs" => ("Slow query threshold (µs)", "Umbral de consulta lenta (µs)"),
        "events" => ("Events", "Eventos"),
        "layer" => ("Layer", "Capa"),
        "operation" => ("Operation", "Operación"),
        "samples" => ("Samples", "Muestras"),
        "failures" => ("Failures", "Errores"),
        "cancellations" => ("Cancellations", "Cancelaciones"),
        "slowDatabaseCalls" => ("Slow database calls", "Consultas lentas"),
        "medianUs" => ("Median (µs)", "Mediana (µs)"),
        "p95Us" => ("95th percentile (µs)", "Percentil 95 (µs)"),
        "p99Us" => ("99th percentile (µs)", "Percentil 99 (µs)"),
        "cacheHits" => ("Cache hits", "Aciertos de caché"),
        "cacheMisses" => ("Cache misses", "Fallos de caché"),
        "requestBytes" => ("Request bytes", "Bytes de solicitud"),
        "responseBytes" => ("Response bytes", "Bytes de respuesta"),
        "queueUs" => ("Queue wait (µs)", "Espera en cola (µs)"),
        "retries" => ("Retries", "Reintentos"),
        "retryCount" => ("Retries", "Reintentos"),
        "cacheHit" => ("Cache hit", "Acierto de caché"),
        "atMs" => ("Completed (Unix ms)", "Finalizado (ms Unix)"),
        "elapsedUs" => ("Elapsed (µs)", "Duración (µs)"),
        "success" => ("Success", "Éxito"),
        "error" => ("Error", "Error"),
        "off" => ("Off", "Desactivado"),
        "timings" => ("Timings", "Tiempos"),
        "detailed" => ("Detailed", "Detallado"),
        "saved" => ("Saved", "Guardado"),
        "bytes" => ("Bytes", "Bytes"),
        "queuedDownloads" => ("Queued downloads", "Descargas en cola"),
        "counts" => ("Counts", "Totales"),
        "books" => ("Books", "Libros"),
        "chapters" => ("Chapters", "Capítulos"),
        "categories" => ("Categories", "Categorías"),
        "mode" => ("Mode", "Modo"),
        "platform" => ("Platform", "Plataforma"),
        "authRequired" => ("Authentication required", "Requiere autenticación"),
        "version" => ("Version", "Versión"),
        "healthy" => ("Healthy", "Correcto"),
        "counted" => ("Counted", "Recuento completado"),
        "missing" => ("Missing", "No disponible"),
        "damaged" => ("Damaged", "Dañado"),
        "needsUpgrade" => ("Upgrade required", "Requiere actualización"),
        "newerSchema" => ("Newer schema", "Esquema más reciente"),
        "unavailable" => ("Unavailable", "No disponible"),
        "busy" => ("Busy", "Ocupado"),
        "inconsistent" => ("Inconsistent", "Incoherente"),
        "timedOut" => ("Timed out", "Tiempo agotado"),
        "local" => ("Local", "Local"),
        "server" => ("Server", "Servidor"),
        "true" => ("Yes", "Sí"),
        "false" => ("No", "No"),
        "result" => ("Result", "Resultado"),
        "progress" => ("Progress", "Progreso"),
        "duration" => ("Duration", "Duración"),
        "noRecords" => ("No records", "Sin registros"),
        "applied" => ("Applied", "Aplicado"),
        "dryRun" => ("Preview", "Vista previa"),
        "ok" => ("OK", "Correcto"),
        "runs" => ("Runs", "Ejecuciones"),
        "runId" => ("Run ID", "ID de ejecución"),
        "command" => ("Command", "Comando"),
        "levels" => ("Levels", "Niveles"),
        "jobs" => ("Concurrency limit", "Límite de concurrencia"),
        "clean" => ("Clean checkout", "Sin cambios locales"),
        "unchanged" => ("Unchanged inputs", "Entradas sin cambios"),
        "recordedAtMs" => ("Recorded at (Unix ms)", "Registro (ms Unix)"),
        "wallMs" => ("Plan time (ms)", "Tiempo de planes (ms)"),
        "checkMs" => ("Checks (ms)", "Comprobaciones (ms)"),
        "idleMs" => ("Estimated idle (ms)", "Inactividad estimada (ms)"),
        "changedRuns" => ("Runs with edits", "Ejecuciones con cambios"),
        "outcomes" => ("Outcomes", "Resultados"),
        "passed" => ("Passed", "Correctas"),
        "failed" => ("Failed", "Fallidas"),
        "blocked" => ("Blocked", "Bloqueadas"),
        "reused" => ("Reused", "Reutilizadas"),
        "no_changes" => ("No changes", "Sin cambios"),
        "repetition" => ("Repeated checks", "Comprobaciones repetidas"),
        "afterFailure" => ("After failure", "Tras un fallo"),
        "recovered" => ("Recovered", "Recuperadas"),
        "repeatPasses" => ("Repeat passes", "Éxitos repetidos"),
        "mixedOutcomeGroups" => ("Mixed outcomes", "Resultados mixtos"),
        "execution" => ("Execution", "Ejecución"),
        "readyWait" => ("Ready wait", "Espera tras preparación"),
        "readyWaitMs" => ("Ready wait (ms)", "Espera tras preparación (ms)"),
        "contended" => ("Resource conflicts", "Conflictos de recursos"),
        "contendedChecks" => ("Contended checks", "Comprobaciones en conflicto"),
        "contentionSamples" => ("Observed checks", "Comprobaciones medidas"),
        "reusePercent" => ("Reused results (%)", "Resultados reutilizados (%)"),
        "contributors" => ("Top contributors", "Mayores aportes"),
        "longestWaits" => ("Longest waits", "Esperas más largas"),
        "verification" => ("Verification", "Verificación"),
        "estimatedIdle" => ("Estimated idle", "Inactividad estimada"),
        "plansByLevel" => ("Plans by level", "Planes por nivel"),
        "fast" => ("Fast", "Rápido"),
        "feature" => ("Feature", "Función"),
        "milestone" => ("Milestone", "Hito"),
        "release" => ("Release", "Lanzamiento"),
        "count" => ("Count", "Cantidad"),
        "totalMs" => ("Total (ms)", "Total (ms)"),
        "p50Ms" => ("P50 (ms)", "P50 (ms)"),
        "p95Ms" => ("P95 (ms)", "P95 (ms)"),
        "id" => ("ID", "ID"),
        "before" => ("Before", "Antes"),
        "after" => ("After", "Después"),
        "beforeMs" => ("Before (ms)", "Antes (ms)"),
        "afterMs" => ("After (ms)", "Después (ms)"),
        "deltaMs" => ("Change (ms)", "Cambio (ms)"),
        "changePercent" => ("Change (%)", "Cambio (%)"),
        "speedup" => ("Speedup factor", "Factor de aceleración"),
        "evidenceScope" => ("Evidence scope", "Alcance de las mediciones"),
        "eligibleForPublication" => ("Publishable inputs", "Entradas aptas para publicar"),
        "reason" => ("Reason", "Motivo"),
        "reasons" => ("Reasons", "Motivos"),
        "reproductionId" => ("Reproduction ID", "ID de reproducción"),
        "recordings" => ("Recordings", "Registros"),
        "replayed" => ("Replayed", "Reproducido"),
        "matchesRecording" => ("Matches recording", "Coincide con el registro"),
        "assertions" => ("Recorded checks", "Comprobaciones registradas"),
        "observedAssertions" => ("Current checks", "Comprobaciones actuales"),
        "recordedRevision" => ("Recorded revision", "Revisión registrada"),
        "currentRevision" => ("Current revision", "Revisión actual"),
        "sameRevision" => ("Same revision", "Misma revisión"),
        "recordedFailure" => ("Recorded failure stage", "Etapa del fallo registrado"),
        "recordedError" => ("Recorded error", "Error registrado"),
        "traceEvents" => ("Trace events", "Eventos de traza"),
        "trace" => ("Trace", "Traza"),
        "network" => ("Network", "Red"),
        "scenario" => ("Scenario", "Escenario"),
        "stage" => ("Stage", "Etapa"),
        "fixture" => ("Test data", "Datos de prueba"),
        "preset" => ("Preset", "Preajuste"),
        "seed" => ("Seed", "Semilla"),
        "fixtureVersion" => ("Test data version", "Versión de los datos de prueba"),
        "name" => ("Name", "Nombre"),
        "value" => ("Value", "Valor"),
        "items" => ("Items", "Elementos"),
        "total" => ("Total", "Total"),
        "title" => ("Title", "Título"),
        "author" => ("Author", "Autor"),
        _ => {
            let mut rendered = String::new();
            for chr in key.chars() {
                if chr.is_uppercase() {
                    rendered.push(' ');
                }
                if rendered.is_empty() {
                    rendered.extend(chr.to_uppercase())
                } else {
                    rendered.push(chr)
                }
            }
            return rendered;
        }
    };
    if es {
        localized.1.into()
    } else {
        localized.0.into()
    }
}
