import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App.jsx'
import MpvOverlay from './components/MpvOverlay.jsx'
import './index.css'

const isOverlay = new URLSearchParams(window.location.search).get('overlay') === '1';

ReactDOM.createRoot(document.getElementById('root')).render(
  <React.StrictMode>
    {isOverlay ? <MpvOverlay /> : <App />}
  </React.StrictMode>,
)
