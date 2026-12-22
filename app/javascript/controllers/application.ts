import { Application } from '@hotwired/stimulus';

const application = Application.start();

application.debug = false;

declare global {
  interface Window {
    Stimulus: Application;
  }
}

window.Stimulus = application;

export { application };
