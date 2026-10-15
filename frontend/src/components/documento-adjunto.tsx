"use client";

import { useState } from "react";
import { FileIcon } from "lucide-react";

import { api } from "@/lib/api";
import { Button } from "@/components/ui/button";

/**
 * Enlace "Ver documento" para un archivo subido.
 *
 * No puede ser un `<a href>`: los archivos ya no son publicos y hay que pedirlos
 * con el token, que un enlace no puede enviar. El componente llama a
 * `api.upload.abrir(url)`, que baja el archivo con `Authorization` y lo abre
 * como blob. Ver el comentario de esa funcion para el detalle de la ventana.
 *
 * Muestra el error en linea (archivo borrado, sesion vencida) en vez de fallar
 * en silencio, que es lo que hacia un `<a>` apuntando a un 403/404.
 */
export function DocumentoAdjunto({
  url,
  label = "Ver documento",
  className,
}: {
  url: string;
  label?: string;
  className?: string;
}) {
  const [abriendo, setAbriendo] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function handleClick() {
    setAbriendo(true);
    setError(null);
    try {
      await api.upload.abrir(url);
    } catch (e: unknown) {
      setError(e instanceof Error ? e.message : "No se pudo abrir el documento");
    } finally {
      setAbriendo(false);
    }
  }

  return (
    <span className="inline-flex flex-col gap-1">
      <Button
        type="button"
        variant="link"
        size="xs"
        className={className}
        onClick={handleClick}
        disabled={abriendo}
      >
        <FileIcon className="size-3.5" />
        {abriendo ? "Abriendo…" : label}
      </Button>
      {error && <span className="text-destructive text-xs">{error}</span>}
    </span>
  );
}
