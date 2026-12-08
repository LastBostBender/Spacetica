module.exports = {
  content: ["./index.html", "./src/**/*.{ts,tsx}"],
  theme: {
    extend: {
      colors: {
        cream: "#111A32",
        carbon: "#E8EDF8",
        swissred: "#B59CFF",
        hairline: "#394B6D",
        muted: "#A8B6D0",
        indigo: "#111A32",
        metal: "#91A4C4",
        geode: "#68D6CE",
        meteor: "#D2AA6B",
      },
      fontFamily: {
        sans: ['"Inter Tight"', "Helvetica Neue", "Arial", "sans-serif"],
        mono: ['"Inter Tight"', "Helvetica Neue", "Arial", "sans-serif"],
      },
      letterSpacing: { swiss: "-0.055em" },
    },
  },
  plugins: [],
};
