import { BrowserRouter, Routes, Route } from "react-router-dom"
import Home from "./pages/Home"
import { About } from "./pages/About"
import Nav from "./components/Nav"
import { lazy } from "react"
const Settings = lazy(() => import("./pages/Settings"))
export default function App() {
  return <BrowserRouter><Nav /><Routes>
    <Route path="/" element={<Home />} />
    <Route path="/about" element={<About />} />
    <Route element={<Settings />} path="/settings" />
    <Route path="/users/:id" element={<UserPage />} />
  </Routes></BrowserRouter>
}
import UserPage from "./pages/User"
