/** @type {import('tailwindcss').Config} */
module.exports = {
  content: ["./index.html", "./src/**/*.{ts,tsx}"],
  theme: {
    extend: {
      colors: {
        cream: "#F5F2EA",
        carbon: "#111111",
        swissred: "#D32F2F",
        hairline: "#DCD7CC",
        muted: "#6F6A61",
      },
      fontFamily: {
        sans: ['"Inter Tight"', "Helvetica Neue", "Arial", "sans-serif"],
        mono: ['"JetBrains Mono"', "monospace"],
      },
      letterSpacing: { swiss: "-0.055em" },
    },
  },
  plugins: [],
};
