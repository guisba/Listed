"use client";

import { Gamepad2, LoaderCircle, PackageSearch, Plus } from "lucide-react";
import { FormEvent, useState } from "react";
import { SteamGamePicker } from "@/components/games/steam-game-picker";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogTitle, DialogTrigger } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { getBrowserSupabase } from "@/lib/supabase/browser";
import { safeSteamImageUrl } from "@/lib/steam/image";
import { normalizeName, safeHttpUrl } from "@/lib/utils";
import { useI18n } from "@/i18n/client";

interface AddGameDialogProps { sessionId: string; userId: string; onAdded: () => void; disabled?: boolean }

export function AddGameDialog({ sessionId, userId, onAdded, disabled }: AddGameDialogProps) {
  const { t } = useI18n();
  const [open, setOpen] = useState(false);
  const [mode, setMode] = useState<"steam" | "manual">("steam");
  const [loading, setLoading] = useState(false);
  const [status, setStatus] = useState<string | null>(null);
  const [manual, setManual] = useState({ name: "", platform: "PC", link: "", description: "", image: "", tags: "", gameMode: "" });

  function finish() {
    setOpen(false);
    setStatus(null);
    onAdded();
  }

  async function addManual(event: FormEvent) {
    event.preventDefault();
    const link = manual.link.trim();
    const image = manual.image.trim();
    if (link && !safeHttpUrl(link)) return setStatus(t("add.linkInvalid"));
    if (image && !safeSteamImageUrl(image)) return setStatus(t("add.imageInvalid"));
    setLoading(true);
    setStatus(null);
    const supabase = getBrowserSupabase();
    if (!supabase) {
      setLoading(false);
      return setStatus(t("add.error"));
    }
    const tags = manual.tags.split(",").map((tag) => tag.trim()).filter(Boolean).slice(0, 30);
    const { error } = await supabase.from("session_games").insert({
      session_id: sessionId,
      source: "manual",
      name: manual.name.trim(),
      normalized_name: normalizeName(manual.name),
      platforms: manual.platform.trim() ? [manual.platform.trim()] : [],
      store_url: link || null,
      image_url: safeSteamImageUrl(image),
      description: manual.description.trim() || null,
      tags,
      features: tags,
      game_mode: manual.gameMode.trim() || null,
      added_by: userId,
    });
    setLoading(false);
    if (error) return setStatus(error.code === "23505" ? t("add.duplicate") : t("add.error"));
    setManual({ name: "", platform: "PC", link: "", description: "", image: "", tags: "", gameMode: "" });
    finish();
  }

  const field = (key: keyof typeof manual) => ({
    value: manual[key],
    onChange: (event: React.ChangeEvent<HTMLInputElement>) => setManual((current) => ({ ...current, [key]: event.target.value })),
  });

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild><Button disabled={disabled}><Plus className="size-4" /> {t("add.trigger")}</Button></DialogTrigger>
      <DialogContent className="!inset-0 !h-[100dvh] !max-h-none !w-full !max-w-none !translate-x-0 !translate-y-0 !rounded-none !p-0 sm:!inset-auto sm:!left-1/2 sm:!top-1/2 sm:!h-[min(80vh,760px)] sm:!w-[min(960px,calc(100vw-48px))] sm:!-translate-x-1/2 sm:!-translate-y-1/2 sm:!rounded-2xl overflow-hidden flex flex-col">
        <header className="shrink-0 border-b border-border px-5 pb-4 pt-5 sm:px-6 sm:pt-6">
          <p className="listed-eyebrow">{t("add.eyebrow")}</p>
          <DialogTitle className="mt-2 text-2xl font-semibold tracking-[-.03em]">{t("add.title")}</DialogTitle>
          <DialogDescription className="mt-2 pr-10 text-sm text-muted-foreground">{t("add.description")}</DialogDescription>
        <div className="mt-4 grid grid-cols-2 gap-1 rounded-lg border border-border bg-secondary p-1" role="tablist" aria-label={t("add.method")}>
          <button type="button" role="tab" aria-selected={mode === "steam"} onClick={() => setMode("steam")} className={`flex h-10 items-center justify-center gap-2 rounded-md text-sm font-semibold transition-colors ${mode === "steam" ? "bg-card text-foreground" : "text-muted-foreground"}`}><PackageSearch className="size-4" /> {t("add.steam")}</button>
          <button type="button" role="tab" aria-selected={mode === "manual"} onClick={() => setMode("manual")} className={`flex h-10 items-center justify-center gap-2 rounded-md text-sm font-semibold transition-colors ${mode === "manual" ? "bg-card text-foreground" : "text-muted-foreground"}`}><Gamepad2 className="size-4" /> {t("add.manual")}</button>
        </div>
        </header>

        {mode === "steam" ? <SteamGamePicker sessionId={sessionId} onAdded={finish} onCancel={() => setOpen(false)} onManualFallback={() => setMode("manual")} /> : (
          <form onSubmit={addManual} className="grid min-h-0 flex-1 gap-4 overflow-y-auto p-5 sm:grid-cols-2 sm:p-6">
            <label className="space-y-2 sm:col-span-2"><span className="text-sm font-semibold">{t("add.name")}</span><Input {...field("name")} placeholder={t("add.namePlaceholder")} required minLength={2} /></label>
            <label className="space-y-2"><span className="text-sm font-semibold">{t("add.platform")}</span><Input {...field("platform")} placeholder={t("add.platformPlaceholder")} /></label>
            <label className="space-y-2"><span className="text-sm font-semibold">{t("add.mode")}</span><Input {...field("gameMode")} placeholder={t("add.modePlaceholder")} /></label>
            <label className="space-y-2 sm:col-span-2"><span className="text-sm font-semibold">{t("add.link")}</span><Input {...field("link")} type="url" placeholder="https://…" /></label>
            <label className="space-y-2 sm:col-span-2"><span className="text-sm font-semibold">{t("add.descriptionField")}</span><Input {...field("description")} maxLength={2000} placeholder={t("add.descriptionPlaceholder")} /></label>
            <label className="space-y-2"><span className="text-sm font-semibold">{t("add.image")}</span><Input {...field("image")} type="url" placeholder="https://shared.akamai.steamstatic.com/…" /></label>
            <label className="space-y-2"><span className="text-sm font-semibold">{t("add.tags")}</span><Input {...field("tags")} placeholder={t("add.tagsPlaceholder")} /></label>
            {status ? <p role="alert" className="rounded-lg bg-destructive/10 p-3 text-sm text-destructive sm:col-span-2">{status}</p> : null}
            <Button type="submit" className="w-full sm:col-span-2" disabled={loading || manual.name.trim().length < 2}>{loading ? <LoaderCircle className="size-4 animate-spin" /> : <Plus className="size-4" />} {t("add.manualAction")}</Button>
          </form>
        )}
      </DialogContent>
    </Dialog>
  );
}
