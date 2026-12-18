import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const supabaseUrl = Deno.env.get("SUPABASE_URL");
const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

if (!supabaseUrl || !serviceRoleKey) {
    throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be configured");
}

const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
        autoRefreshToken: false,
        persistSession: false,
    },
});

const corsHeaders = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const prices: Record<string, Record<string, number>> = {
    "3v3": {
        u8_3v3: 600,
        u10_3v3: 700,
        u12_3v3: 800,
        "13-15_3v3": 1200,
        "16-18_3v3": 1800,
        "19-23_3v3": 2400,
        open_3v3: 3200,
    },
    "1v1": {
        "8-10_1v1": 40,
        u12_1v1: 50,
        "13-15_1v1": 60,
        "16-18_1v1": 80,
        "19-23_1v1": 100,
        open_1v1: 200,
    },
    crossbar: {
        "8-12_cb": 40,
        "13-15_cb": 60,
        "16-18_cb": 80,
        "19-23_cb": 100,
        open_cb: 200,
    },
};

class RequestError extends Error {
    constructor(
        message: string,
        public readonly status: number,
    ) {
        super(message);
    }
}

function jsonResponse(body: Record<string, unknown>, status: number) {
    return new Response(JSON.stringify(body), {
        status,
        headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
    });
}

function getString(form: FormData, name: string, maximumLength: number): string {
    const value = form.get(name);
    if (typeof value !== "string") {
        throw new RequestError("ข้อมูลใบสมัครไม่ครบถ้วน", 400);
    }

    const normalized = value.trim();
    if (!normalized || normalized.length > maximumLength) {
        throw new RequestError("กรุณาตรวจสอบข้อมูลใบสมัคร", 400);
    }
    return normalized;
}

function getStringArray(form: FormData, name: string): string[] {
    const value = getString(form, name, 4096);
    let parsed: unknown;
    try {
        parsed = JSON.parse(value);
    } catch {
        throw new RequestError("รูปแบบข้อมูลสมาชิกทีมไม่ถูกต้อง", 400);
    }
    if (!Array.isArray(parsed) || parsed.some((item) => typeof item !== "string")) {
        throw new RequestError("รูปแบบข้อมูลสมาชิกทีมไม่ถูกต้อง", 400);
    }
    return parsed.map((item: string) => item.trim());
}

function normalizePhone(value: string): string {
    if (!/^[0-9+\s()-]+$/.test(value)) {
        throw new RequestError("กรุณาตรวจสอบรูปแบบเบอร์โทรศัพท์", 400);
    }
    const digits = value.replace(/\D/g, "");
    if (!/^[0-9]{9,10}$/.test(digits)) {
        throw new RequestError("กรุณากรอกเบอร์โทรศัพท์ 9–10 หลัก", 400);
    }
    return digits;
}

function validateTeamMembers(
    activityType: string,
    names: string[],
    phones: string[],
): { names: string[]; phones: string[] } {
    if (activityType !== "3v3") {
        if (names.length !== 0 || phones.length !== 0) {
            throw new RequestError("รายการแข่งขันเดี่ยวไม่รองรับข้อมูลสมาชิกทีม", 400);
        }
        return { names, phones };
    }

    if (
        names.length !== 6 ||
        names.some((name) => !name || name.length > 120)
    ) {
        throw new RequestError("ฟุตบอล 3 คนต้องกรอกชื่อสมาชิกทีมให้ครบ 6 คน", 400);
    }
    const normalizedNames = names.map((name) =>
        name.normalize("NFKC").replace(/\s+/g, " ").trim().toLocaleLowerCase()
    );
    if (new Set(normalizedNames).size !== normalizedNames.length) {
        throw new RequestError("รายชื่อสมาชิกทีมต้องไม่ซ้ำกัน", 400);
    }

    if (phones.length !== 6) {
        throw new RequestError("รูปแบบเบอร์โทรสมาชิกทีมไม่ถูกต้อง", 400);
    }
    const normalizedPhones = phones.map((phone) => phone ? normalizePhone(phone) : "");
    const enteredPhones = normalizedPhones.filter(Boolean);
    if (enteredPhones.length < 3 || new Set(enteredPhones).size !== enteredPhones.length) {
        throw new RequestError("ต้องมีเบอร์โทรสมาชิกทีมที่ถูกต้องและไม่ซ้ำกันอย่างน้อย 3 คน", 400);
    }
    return { names, phones: normalizedPhones };
}

async function inspectImage(file: File): Promise<{
    bytes: Uint8Array;
    contentType: string;
    extension: string;
}> {
    if (file.size === 0 || file.size > 5 * 1024 * 1024) {
        throw new RequestError("กรุณาแนบไฟล์ภาพขนาดไม่เกิน 5 MB", 400);
    }

    const bytes = new Uint8Array(await file.arrayBuffer());
    const startsWith = (...signature: number[]) =>
        signature.every((value, index) => bytes[index] === value);
    if (startsWith(0xff, 0xd8, 0xff)) {
        return { bytes, contentType: "image/jpeg", extension: "jpg" };
    }
    if (
        startsWith(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
    ) {
        return { bytes, contentType: "image/png", extension: "png" };
    }
    if (
        bytes.length >= 12 &&
        String.fromCharCode(...bytes.slice(0, 4)) === "RIFF" &&
        String.fromCharCode(...bytes.slice(8, 12)) === "WEBP"
    ) {
        return { bytes, contentType: "image/webp", extension: "webp" };
    }
    if (
        String.fromCharCode(...bytes.slice(0, 6)) === "GIF87a" ||
        String.fromCharCode(...bytes.slice(0, 6)) === "GIF89a"
    ) {
        return { bytes, contentType: "image/gif", extension: "gif" };
    }
    throw new RequestError("ไฟล์ที่แนบไม่ใช่ภาพ JPG, PNG, GIF หรือ WEBP", 400);
}

async function submitRegistration(request: Request): Promise<Response> {
    const contentLength = Number(request.headers.get("content-length"));
    if (Number.isFinite(contentLength) && contentLength > 5 * 1024 * 1024 + 128 * 1024) {
        throw new RequestError("ขนาดข้อมูลที่ส่งเกินกำหนด", 413);
    }
    if (!request.headers.get("content-type")?.startsWith("multipart/form-data")) {
        throw new RequestError("รูปแบบคำขอไม่ถูกต้อง", 415);
    }

    let form: FormData;
    try {
        form = await request.formData();
    } catch {
        throw new RequestError("อ่านข้อมูลใบสมัครไม่สำเร็จ", 400);
    }

    const registrationId = getString(form, "registrationId", 36);
    if (
        !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
            .test(registrationId)
    ) {
        throw new RequestError("รหัสใบสมัครไม่ถูกต้อง", 400);
    }

    const teamName = getString(form, "teamName", 120);
    const contactName = getString(form, "contactName", 120);
    const phone = normalizePhone(getString(form, "phone", 20));
    const lineId = getString(form, "lineId", 100);
    const activityType = getString(form, "activityType", 20);
    const ageGroup = getString(form, "ageGroup", 20);
    const amount = Number(getString(form, "amount", 20));
    const amountForCategory = prices[activityType]?.[ageGroup];
    if (!amountForCategory || amount !== amountForCategory) {
        throw new RequestError("ประเภทการแข่งขันหรือค่าสมัครไม่ถูกต้อง กรุณาโหลดหน้าเว็บใหม่", 400);
    }

    const team = validateTeamMembers(
        activityType,
        getStringArray(form, "teamMembers"),
        getStringArray(form, "teamMemberPhones"),
    );
    const file = form.get("slip");
    if (!(file instanceof File)) {
        throw new RequestError("กรุณาแนบไฟล์สลิป", 400);
    }
    const image = await inspectImage(file);

    const { data: settings, error: settingsError } = await supabase
        .from("registration_settings")
        .select("deadline_at")
        .eq("id", 1)
        .single();
    if (settingsError) {
        throw settingsError;
    }
    if (!settings) {
        throw new Error("Registration deadline is not configured");
    }
    const deadlineTime = Date.parse(settings.deadline_at);
    if (!Number.isFinite(deadlineTime)) {
        throw new Error("Registration deadline is invalid");
    }
    if (Date.now() >= deadlineTime) {
        throw new RequestError("ปิดรับสมัครแล้ว ไม่สามารถส่งใบสมัครใหม่ได้", 409);
    }

    const slipPath = `${activityType}/${registrationId}/slip.${image.extension}`;
    const { error: uploadError } = await supabase.storage
        .from("registration-slips")
        .upload(slipPath, image.bytes, {
            contentType: image.contentType,
            upsert: false,
        });
    if (uploadError) {
        throw uploadError;
    }

    const { error: insertError } = await supabase
        .from("registrations")
        .insert({
            id: registrationId,
            team_name: teamName,
            contact_name: contactName,
            phone,
            line_id: lineId,
            activity_type: activityType,
            age_group: ageGroup,
            amount_thb: amountForCategory,
            slip_path: slipPath,
            team_members: team.names,
            team_member_phones: team.phones,
        });
    if (insertError) {
        const { error: cleanupError } = await supabase.storage
            .from("registration-slips")
            .remove([slipPath]);
        if (cleanupError) {
            console.error("Failed to remove an orphaned registration slip:", cleanupError);
        }
        if (insertError.message.includes("Registration closed")) {
            throw new RequestError("ปิดรับสมัครแล้ว ไม่สามารถส่งใบสมัครใหม่ได้", 409);
        }
        throw insertError;
    }

    return jsonResponse({
        registrationId,
        amountThb: amountForCategory,
    }, 201);
}

Deno.serve(async (request: Request) => {
    if (request.method === "OPTIONS") {
        return new Response("ok", { headers: corsHeaders });
    }
    if (request.method !== "POST") {
        return jsonResponse({ error: "รองรับเฉพาะการส่งใบสมัคร" }, 405);
    }

    try {
        return await submitRegistration(request);
    } catch (error) {
        if (error instanceof RequestError) {
            return jsonResponse({ error: error.message }, error.status);
        }
        console.error("Registration submission failed:", error);
        return jsonResponse({ error: "ส่งใบสมัครไม่สำเร็จ กรุณาลองใหม่อีกครั้ง" }, 500);
    }
});
