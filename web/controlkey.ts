/** The control password as this tab holds it. Its own module so the desktop bundle
 *  (desk.ts, loaded on demand) can read it without pulling in the terminal's state. */
export const KEY = 'guildhall.control'
export const token = () => sessionStorage.getItem(KEY) ?? ''
