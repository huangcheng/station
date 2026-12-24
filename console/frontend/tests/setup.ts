import '@testing-library/jest-dom/vitest'

// jsdom has no layout: Radix's Select scrolls its chosen option into view
Element.prototype.scrollIntoView = Element.prototype.scrollIntoView ?? function () {}
