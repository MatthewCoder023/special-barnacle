import { handleCallback } from "../_shared/tesla_pilot.ts";
import { servePilot } from "../_shared/tesla_store.ts";

Deno.serve((request: Request) => servePilot(request, handleCallback));
