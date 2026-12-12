import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],

  server: {
    // strictPort matters more than it looks. The dev origin is registered as a
    // redirect URI in the Entra app registration, and Entra matches redirect
    // URIs exactly. If Vite silently moved to 5174 because 5173 was busy,
    // sign-in would fail with an error that blames the redirect URI and gives
    // no hint that the port changed.
    port: 5173,
    strictPort: true,
  },

  build: {
    outDir: "dist",
    // No source maps in the deployed bundle: they would publish the original
    // source, and nothing here needs debugging in production.
    sourcemap: false,
  },
});
