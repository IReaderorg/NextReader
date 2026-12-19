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
        "downloadedChapters" => ("Downloaded chapters", "Capítulos descargados"),
        "unreadChapters" => ("Unread chapters", "Capítulos sin leer"),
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
