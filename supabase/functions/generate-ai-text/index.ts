import { createClient } from "https://esm.sh/@supabase/supabase-js@2.7.1";
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

// Prefer the new Supabase secret key. The legacy key is only a fallback while migrating.
function supabaseSecretKey(): string {
  try {
    const key = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}")["default"];
    if (key) {
      console.log("Supabase key in use: new secret key");
      return key;
    }
  } catch {
    // Fall through to the legacy key.
  }
  console.warn("Supabase key in use: LEGACY key");
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}

const allowedOrigins = new Set([
  "https://afriquecon.vercel.app",
  "https://afriquecon.com",
  "https://www.afriquecon.com",
  "http://localhost:5173",
  "http://localhost:4173",
]);

const supabase = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  supabaseSecretKey(),
);

function headersFor(req: Request) {
  const origin = req.headers.get("origin") ?? "";
  return {
    "Access-Control-Allow-Origin": allowedOrigins.has(origin) ? origin : "https://www.afriquecon.com",
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-forwarded-for",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
    "Content-Type": "application/json",
  };
}

function json(req: Request, body: unknown, status: number) {
  return new Response(JSON.stringify(body), { status, headers: headersFor(req) });
}

async function hashClientKey(req: Request) {
  const forwarded = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  const ip = forwarded || req.headers.get("x-real-ip") || "anonymous";
  const bytes = new TextEncoder().encode(ip);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest)).map((value) => value.toString(16).padStart(2, "0")).join("");
}

// Stop waiting for a slow provider and move on to the next one.
const GEMINI_TIMEOUT_MS = 12_000;
const OPENROUTER_TIMEOUT_MS = 15_000;

// Providers may return a string or a list of parts. Always give the website plain text.
function toText(content: unknown): string {
  if (typeof content === "string") return content.trim();
  if (!Array.isArray(content)) return "";
  return content
    .filter((part) => part && !part.thought && typeof part.text === "string")
    .map((part) => part.text)
    .join("")
    .trim();
}

async function callGemini(apiKey: string, model: string, prompt: string) {
  const endpoint = `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`;
  const response = await fetch(endpoint, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-goog-api-key": apiKey,
    },
    body: JSON.stringify({
      contents: [{ parts: [{ text: prompt }] }],
      generationConfig: { thinkingConfig: { thinkingLevel: "low" } },
    }),
    signal: AbortSignal.timeout(GEMINI_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`Gemini request failed with status ${response.status}`);
  const data = await response.json();
  return toText(data?.candidates?.[0]?.content?.parts);
}

async function callOpenRouter(apiKey: string, prompt: string) {
  const response = await fetch("https://openrouter.ai/api/v1/chat/completions", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${apiKey}`,
      "Content-Type": "application/json",
      "HTTP-Referer": "https://www.afriquecon.com",
      "X-Title": "Afrique-con PLC",
    },
    body: JSON.stringify({ model: "openrouter/auto", messages: [{ role: "user", content: prompt }] }),
    signal: AbortSignal.timeout(OPENROUTER_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`OpenRouter request failed with status ${response.status}`);
  const data = await response.json();
  return toText(data?.choices?.[0]?.message?.content);
}

serve(async (req) => {
  const headers = headersFor(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return json(req, { error: "Method not allowed" }, 405);

  const origin = req.headers.get("origin");
  if (origin && !allowedOrigins.has(origin)) return json(req, { error: "Origin not allowed" }, 403);

  try {
    const payload = await req.json();
    const prompt = typeof payload?.prompt === "string" ? payload.prompt.trim() : "";
    if (!prompt) return json(req, { error: "Missing prompt" }, 400);
    // The assistant sends live route and agency context along with the user's
    // question. Keep a generous bound while still preventing oversized abuse.
    if (prompt.length > 12000) return json(req, { error: "Prompt is too long" }, 413);

    const key = `ai:${await hashClientKey(req)}`;
    const { data: allowed, error: rateError } = await supabase.rpc("consume_ai_rate_limit", {
      p_key: key,
      p_limit: 10,
      p_window_seconds: 600,
    });
    if (rateError) {
      console.error("AI rate-limit check failed", rateError);
      return json(req, { error: "AI service temporarily unavailable" }, 503);
    }
    if (!allowed) return new Response(JSON.stringify({ error: "Too many AI requests. Please try again later." }), {
      status: 429,
      headers: { ...headers, "Retry-After": "600" },
    });

  const providers = [
    { key: Deno.env.get("GEMINI_3_FLASH_KEY"), model: "gemini-3-flash-preview" },
    { key: Deno.env.get("GEMINI_3_5_FLASH_KEY"), model: "gemini-3.5-flash" },
  ].filter((provider): provider is { key: string; model: string } => Boolean(provider.key));
  for (const provider of providers) {
    try {
      const started = Date.now();
      const text = await callGemini(provider.key, provider.model, prompt);
      console.log(`Gemini ${provider.model} answered in ${Date.now() - started} ms`);
      if (text) return json(req, { text, provider: "Gemini" }, 200);
    } catch (error) { console.warn(`Gemini ${provider.model} provider failed`, error); }
    }

    const openRouterKey = Deno.env.get("OPENROUTER_API_KEY");
    if (openRouterKey) {
      const text = await callOpenRouter(openRouterKey, prompt);
      if (!text) throw new Error("OpenRouter returned an empty answer");
      return json(req, { text, provider: "OpenRouter" }, 200);
    }
    return json(req, { error: "AI providers are not configured" }, 503);
  } catch (error) {
    console.error("AI request failed", error);
    return json(req, { error: "Unable to generate a response" }, 502);
  }
});
