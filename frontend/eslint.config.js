import js from "@eslint/js";
import globals from "globals";
import reactHooks from "eslint-plugin-react-hooks";

export default [
  { ignores: ["dist/**", "node_modules/**"] },
  js.configs.recommended,
  // configs.flat is a namespace of flat-config presets, not a preset itself.
  // The top-level configs.recommended is still eslintrc-shaped and declares
  // plugins as an array, which ESLint 10 rejects.
  reactHooks.configs.flat["recommended-latest"],
  {
    files: ["src/**/*.{js,jsx}"],
    languageOptions: {
      ecmaVersion: "latest",
      sourceType: "module",
      globals: globals.browser,
      parserOptions: {
        ecmaFeatures: { jsx: true },
      },
    },
  },
];
