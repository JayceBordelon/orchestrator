import { createBrowserRouter } from "react-router"
import Root from "./Root"
import Dashboard from "./routes/Dashboard"
export const router = createBrowserRouter([
  { path: "/", Component: Root },
  { path: "/dashboard", element: <Dashboard /> },
  { path: "/reports", lazy: () => import("./routes/Reports") },
])
