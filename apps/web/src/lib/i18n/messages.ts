import { en } from "./en";

/**
 * The copy contract every locale must satisfy. Derived from the English catalog
 * so the message shape has exactly one source of truth.
 */
export type AppMessages = typeof en;
